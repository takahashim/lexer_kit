# frozen_string_literal: true

require_relative "builder/token_def"
require_relative "builder/mode_def"
require_relative "builder/compiler"
require_relative "builder/conflict_detector"
require_relative "builder/validator"

module LexerKit
  # Builder provides the DSL for defining lexers.
  class Builder
    # DSL methods for defining lexers.
    # These methods are available within the `LexerKit.build` block.
    module DSL
      # Define a token
      # @param name [Symbol] token name
      # @param pattern [String, Regexp] pattern to match
      # @param skip [Boolean] skip this token (don't emit)
      # @param push [Symbol] push mode after match
      # @param pop [Boolean] pop mode after match
      # @param meta [Hash] optional metadata for this token
      def token(name, pattern, skip: false, push: nil, pop: false, meta: nil)
        location = caller_locations(1, 1).first
        token_def = TokenDef.new(
          name: dsl_name(name, location),
          pattern: pattern,
          skip: skip,
          push: push && dsl_name(push, location),
          pop: pop,
          meta: meta,
          location: location
        )
        current_mode_def.add_token(token_def)
        @token_defs << token_def
      end

      # Define a keyword of the current mode: a token of a Regexp pattern in this mode whose match is
      # exactly the keyword string is named by the keyword instead.
      # @param name [Symbol] keyword token name
      # @param value [String] keyword string
      def keyword(name, value)
        add_keyword(name, value, caller_locations(1, 1).first)
      end

      # Define multiple keywords at once
      # @param names [Array<Symbol>] keyword values (upcased for token names)
      # @example
      #   define_keywords :if, :else, :while
      #   # equivalent to:
      #   # keyword :IF, "if"
      #   # keyword :ELSE, "else"
      #   # keyword :WHILE, "while"
      def define_keywords(*names)
        location = caller_locations(1, 1).first
        names.each do |name|
          token_name = name.to_s.upcase.to_sym
          value = name.to_s.downcase
          add_keyword(token_name, value, location)
        end
      end

      # Define a mode
      # @param name [Symbol] mode name
      # @yield mode definition block
      # Defining a mode again adds to it.
      def mode(name, &)
        location = caller_locations(1, 1).first
        name = dsl_name(name, location)
        if @inner_modes.include?(name)
          raise LexerKit::BuildError.from_location(location, "mode :#{name} is the inner mode of a delimited")
        end

        define_mode(name, location, &)
      end

      # Define a delimited section (for templates)
      # Scans text until the delimiter is found, then pushes the inner mode, made of the block's
      # definitions and named `<name>_inner`. The inner mode pops back with a token of `pop: true`.
      #
      # @param name [Symbol] text token name
      # @param delimiter [String] delimiter that marks the end of text
      # @param escape [String, nil] escape sequence that prevents delimiter match
      #
      # @example
      #   delimited :TEXT, delimiter: "{[" do
      #     token :CLOSE, "]}", pop: true  # closing delimiter handled here
      #   end
      #
      # @example with escape
      #   delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
      #     # {[{]} is treated as escaped delimiter and does not close TEXT
      #   end
      def delimited(name, delimiter: nil, escape: nil, skip: false, &block)
        location = caller_locations(1, 1).first
        raise LexerKit::BuildError.from_location(location, "delimited requires `delimiter:` parameter") unless delimiter
        raise LexerKit::BuildError.from_location(location, "delimited requires a block for its inner mode") unless block

        name = dsl_name(name, location)
        inner_mode = :"#{name}_inner"
        if @mode_defs.key?(inner_mode)
          raise LexerKit::BuildError.from_location(location, "mode :#{inner_mode} is already defined")
        end

        token_def = add_delimited_token(name: name, delimiter: delimiter, escape: escape, skip: skip, location: location)
        @inner_modes << inner_mode
        define_mode(inner_mode, location, &block)
        token_def.inner_mode = inner_mode
      end

      # Define a scan-until section with open/close delimiters.
      #
      # @param name [Symbol] token name for the scanned content
      # @param open [String] opening delimiter
      # @param close [String] closing delimiter
      # @param escape [String, nil] escape sequence that prevents close match
      # @param skip [Boolean] skip emitting the content token
      def scan_until(name, open: nil, close: nil, escape: nil, skip: false)
        location = caller_locations(1, 1).first
        unless open
          message = "scan_until requires `open:` parameter"
          raise LexerKit::BuildError.from_location(location, message)
        end
        unless close
          message = "scan_until requires `close:` parameter"
          raise LexerKit::BuildError.from_location(location, message)
        end
        unless open.is_a?(String) && !open.empty?
          raise LexerKit::BuildError.from_location(location, "scan_until needs a nonempty String `open:`")
        end

        name = dsl_name(name, location)

        mode_name = next_internal_mode_name(name)
        token :"#{name}_OPEN_#{@internal_mode_counter}", open, skip: true, push: mode_name

        define_mode(mode_name, location) do
          add_delimited_token(name: name, delimiter: close, escape: escape, pop: true, skip: skip, location: location,
                              scan_open: open)
        end
      end

      # Get or set the version
      # @param v [Integer, nil] version to set, or nil to get current
      # @return [Integer] current version
      def version(v = nil)
        if v.nil?
          @version
        else
          @version = v
        end
      end
    end

    include DSL

    attr_reader :token_defs, :mode_defs

    # Error token is always :INVALID
    # @return [Symbol] :INVALID
    def error_token
      :INVALID
    end

    def initialize
      @token_defs = []
      @mode_defs = { default: ModeDef.new(:default, location: nil) }
      @current_mode = :default
      @inner_modes = []
      @version = 1
      @internal_mode_counter = 0
    end

    # Compile to IR
    # @return [IR::CompiledProgram]
    # @raise [BuildError, CompileError] if the definitions are invalid or do not fit the program binary
    def compile
      Validator.new(self).validate!
      program = Compiler.new(self).compile
      begin
        binary = program.to_binary
      rescue ArgumentError => e
        raise LexerKit::CompileError, e.message
      end
      program.load_rust_native(binary) if LexerKit.native?
      program
    end

    # Check for pattern conflicts
    # @return [Array<ConflictDetector::Conflict>]
    def check_conflicts
      ConflictDetector.new(self).detect
    end

    # Check for pattern conflicts and print warnings
    # @param io [IO] output stream (default: $stderr)
    # @return [Array<ConflictDetector::Conflict>]
    def check_conflicts!(io: $stderr)
      conflicts = check_conflicts
      conflicts.each do |conflict|
        io.puts "warning: #{conflict.token1} vs #{conflict.token2}: #{conflict.description}"
      end
      conflicts
    end

    private

    def current_mode_def
      @mode_defs[@current_mode]
    end

    # Define or reopen a mode and run its block with the mode current.
    def define_mode(name, location, &block)
      old_mode = @current_mode
      @mode_defs[name] ||= ModeDef.new(name, location: location)
      @current_mode = name
      instance_eval(&block) if block
    ensure
      @current_mode = old_mode
    end

    # A token or mode name as a Symbol: a String is converted, anything else is an error.
    def dsl_name(name, location)
      return name if name.is_a?(Symbol)
      return name.to_sym if name.is_a?(String) && !name.empty?

      raise LexerKit::BuildError.from_location(location, "a name must be a Symbol or String, got #{name.inspect}")
    end

    # Define a keyword, reporting errors at location (the user's call, not this file).
    def add_keyword(name, value, location)
      name = dsl_name(name, location)
      if name == :INVALID
        raise LexerKit::BuildError.from_location(location, ":INVALID is reserved for error tokens")
      end

      unless value.is_a?(String)
        raise LexerKit::BuildError.from_location(location, "keyword :#{name} needs a String, got #{value.inspect}")
      end

      current_mode_def.add_keyword(KeywordDef.new(name: name, value: value.dup.freeze, location: location))
    end

    # Generate unique internal mode name for scan_until etc.
    def next_internal_mode_name(base_name)
      @internal_mode_counter += 1
      :"__#{base_name}_#{@internal_mode_counter}"
    end

    # Internal helper for creating delimited token definitions.
    def add_delimited_token(name:, delimiter:, location:, escape: nil, pop: false, skip: false, scan_open: nil)
      token_def = TokenDef.new(
        name: name,
        pattern: nil,
        delimited: true,
        delimiter: delimiter,
        escape: escape,
        pop: pop,
        skip: skip,
        scan_open: scan_open,
        location: location
      )
      current_mode_def.add_token(token_def)
      current_mode_def.delimited = token_def
      @token_defs << token_def
      token_def
    end
  end
end
