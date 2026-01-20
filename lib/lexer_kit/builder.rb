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
          name: name,
          pattern: pattern,
          skip: skip,
          push: push,
          pop: pop,
          meta: meta,
          location: location
        )
        current_mode_def.add_token(token_def)
        @token_defs << token_def
      end

      # Define a keyword (matched after identifier, checked by lookup)
      # @param name [Symbol] keyword token name
      # @param value [String] keyword string
      def keyword(name, value)
        @keywords[value.freeze] = name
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
        names.each do |name|
          token_name = name.to_s.upcase.to_sym
          value = name.to_s.downcase
          keyword(token_name, value)
        end
      end

      # Define a mode
      # @param name [Symbol] mode name
      # @yield mode definition block
      def mode(name, &block)
        location = caller_locations(1, 1).first
        mode_def = ModeDef.new(name, location: location)
        @mode_defs[name] = mode_def

        old_mode = @current_mode
        @current_mode = name
        instance_eval(&block) if block
        @current_mode = old_mode
      end

      # Define a delimited section (for templates)
      # Scans text until the delimiter is found, then switches to inner mode.
      # The closing delimiter should be handled by a token in the inner mode with `pop: true`.
      #
      # @param name [Symbol] text token name
      # @param delimiter [String] delimiter that marks the end of text
      # @param escape [String, nil] escape sequence that prevents delimiter match
      #
      # @example
      #   delimited :TEXT, delimiter: "{["
      #   mode :tag do
      #     token :CLOSE, "]}", pop: true  # closing delimiter handled here
      #   end
      #
      # @example with escape
      #   delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
      #     # {[{]} is treated as escaped delimiter and does not close TEXT
      #   end
      def delimited(name, delimiter: nil, escape: nil, pop: false, skip: false, &block)
        unless delimiter
          location = caller_locations(1, 1).first
          message = "delimited requires `delimiter:` parameter"
          raise LexerKit::BuildError.from_location(location, message)
        end
        location = caller_locations(1, 1).first

        token_def = add_delimited_token(
          name: name,
          delimiter: delimiter,
          escape: escape,
          pop: pop,
          skip: skip,
          location: location
        )

        # If block given, define inner mode
        return unless block

        inner_mode = :"#{name}_inner"
        mode(inner_mode, &block)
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

        mode_name = next_internal_mode_name(name)
        token :"#{name}_OPEN_#{@internal_mode_counter}", open, skip: true, push: mode_name

        mode(mode_name) do
          delimited(name, delimiter: close, escape: escape, pop: true, skip: skip)
        end
      end

      # Define a text block (e.g., Jsonnet ||| ... |||)
      #
      # The opening delimiter is matched in the current mode and pushes a
      # generated inner mode that emits the text block token. The closing
      # delimiter is handled by the inner mode and pops back to the previous mode.
      #
      # @param name [Symbol] text token name
      # @param open [String] opening delimiter
      # @param close [String] closing delimiter
      # @param indent [Symbol] :same_or_less (close at indent <= open) or :none (close at any BOL)
      # @param escape [String, nil] escape sequence to ignore as closing delimiter
      def text_block(name, open: nil, close: nil, indent: :same_or_less, escape: nil)
        location = caller_locations(1, 1).first
        unless open
          message = "text_block requires `open:` parameter"
          raise LexerKit::BuildError.from_location(location, message)
        end
        unless close
          message = "text_block requires `close:` parameter"
          raise LexerKit::BuildError.from_location(location, message)
        end
        unless %i[same_or_less none].include?(indent)
          message = "text_block indent must be :same_or_less or :none"
          raise LexerKit::BuildError.from_location(location, message)
        end

        mode_name = :"#{name}_text"
        token :"#{name}_OPEN", open, skip: true, push: mode_name

        mode(mode_name) do
          add_delimited_token(
            name: name,
            delimiter: close,
            pop: true,
            text_block: {
              open_len: open.bytesize,
              indent: indent,
              escape: escape
            },
            location: location
          )
        end
      end

      # Define error token (deprecated)
      # @deprecated :INVALID is automatically used as the error token
      # @param name [Symbol] error token name (ignored)
      def error(name)
        location = caller_locations(1, 1).first
        message = "error DSL is deprecated. :INVALID is automatically used as the error token"
        warn "#{location}: warning: #{message}"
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

    attr_reader :token_defs, :mode_defs, :keywords

    # Error token is always :INVALID
    # @return [Symbol] :INVALID
    def error_token
      :INVALID
    end

    def initialize
      @token_defs = []
      @mode_defs = { default: ModeDef.new(:default, location: nil) }
      @current_mode = :default
      @keywords = {}
      @version = 1
      @internal_mode_counter = 0
    end

    # Compile to IR
    # @return [IR::CompiledProgram]
    def compile
      Validator.new(self).validate!
      program = Compiler.new(self).compile
      program.load_native! if LexerKit.native?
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

    # Generate unique internal mode name for scan_until etc.
    def next_internal_mode_name(base_name)
      @internal_mode_counter += 1
      :"__#{base_name}_#{@internal_mode_counter}"
    end

    # Internal helper for creating delimited token definitions
    # Used by both `delimited` and `text_block` DSL methods
    def add_delimited_token(name:, delimiter:, location:, escape: nil, pop: false, skip: false, text_block: nil)
      token_def = TokenDef.new(
        name: name,
        pattern: nil,
        delimited: true,
        delimiter: delimiter,
        escape: escape,
        pop: pop,
        skip: skip,
        text_block: text_block,
        location: location
      )
      current_mode_def.add_token(token_def)
      current_mode_def.delimited = token_def
      @token_defs << token_def
      token_def
    end
  end
end
