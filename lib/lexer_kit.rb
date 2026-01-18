# frozen_string_literal: true

require_relative "lexer_kit/version"
require_relative "lexer_kit/core"      # Load first (errors depend on Core::Source, Core::Diagnostic)
require_relative "lexer_kit/errors"    # Load after core
require_relative "lexer_kit/ir"
require_relative "lexer_kit/dfa"
require_relative "lexer_kit/builder"
require_relative "lexer_kit/format"

# Load LexStream base class first (before C extension)
require_relative "lexer_kit/lex_stream"

# Load VM module (provides Ruby API for internal operations)
require_relative "lexer_kit/vm"

# Load Trie class (for testing and internal use)
require_relative "lexer_kit/trie"

# Try to load C extension (defines LexStreamNative < LexStream)
begin
  require "lexer_kit/lexer_kit_ext"
  LEXER_KIT_NATIVE = true
rescue LoadError
  LEXER_KIT_NATIVE = false
end

module LexerKit
  # Backend configuration for VM execution
  # :c (default) - Use C extension
  # :rust - Use Rust extension
  @backend = :c

  class << self
    attr_accessor :backend

    # Check if Rust backend should be used
    # @return [Boolean]
    def use_rust?
      @backend == :rust
    end

    # Configure backend from environment variable
    # Call this in spec_helper to enable LEXER_KIT_BACKEND=rust
    def configure_backend_from_env!
      if ENV["LEXER_KIT_BACKEND"] == "rust"
        require_relative "lexer_kit/rust_vm"
        if RustVM.available?
          @backend = :rust
        else
          warn "LEXER_KIT_BACKEND=rust but Rust extension not available, using C"
        end
      end
    end
  end

  module RegexAstProvider
    def to_ast
      raise NotImplementedError
    end

    def to_regex
      DFA::RegexAST::Regex.new(ast: to_ast, case_insensitive: false)
    end
  end

  # Create a UTF-8 range pattern for the LexerKit regex engine.
  #
  # Accepted inputs:
  # - "あ" (single character)
  # - "あ".."ん" (Range, inclusive)
  # - Integer codepoint ranges (e.g., 0x3041..0x3096)
  #
  # Notes:
  # - Exclusive ranges (e.g., "a"..."z") are not supported.
  # - Multi-character strings like "abc" are not supported.
  # - Range endpoints must be single characters or integers.
  def self.utf8_range(*ranges)
    require_relative "lexer_kit/dfa/utf8_range_pattern"
    parsed = ranges.map { |range| parse_range_codepoints(range) }
    DFA::Utf8RangePattern.new(parsed)
  end

  def self.parse_range_codepoints(range)
    if range.is_a?(Range)
      raise ArgumentError, "utf8_range does not support exclusive ranges" if range.exclude_end?

      start_cp = range.begin.is_a?(Integer) ? range.begin : single_char_ord(range.begin.to_s)
      end_cp = range.end.is_a?(Integer) ? range.end : single_char_ord(range.end.to_s)
      return [start_cp, end_cp]
    end

    str = range.to_s

    cp = single_char_ord(str)
    [cp, cp]
  end

  def self.single_char_ord(str)
    raise ArgumentError, "utf8_range expects a single character, got #{str.inspect}" unless str.length == 1

    str.ord
  end

  private_class_method :parse_range_codepoints
  private_class_method :single_char_ord

  # Check if native C extension is available
  # @return [Boolean]
  def self.native?
    LEXER_KIT_NATIVE
  end

  # Build a lexer from DSL
  # @yield [Builder] DSL block
  # @return [Builder] configured builder
  def self.build(&block)
    Builder.new.tap { |b| b.instance_eval(&block) if block }
  end

  # Load a compiled lexer from .lkt1 or .lkb1 file
  #
  # @param path [String] path to lexer file (relative or absolute)
  # @return [IR::CompiledProgram] compiled lexer program
  # @raise [ArgumentError] if file not found or invalid extension
  #
  # @example Load from relative path
  #   LexerKit.load_lexer("lexers/json.lkt1")
  #   LexerKit.load_lexer(File.expand_path("../data/json.lkt1", __dir__))
  #
  # @example Load from absolute path
  #   LexerKit.load_lexer("/path/to/json.lkt1")
  def self.load_lexer(path)
    # Expand relative/absolute paths from current directory
    path = File.expand_path(path)

    raise ArgumentError, "Lexer not found: #{path}" unless File.exist?(path)

    if path.end_with?(".lkt1")
      Format::LKT1.load(path).program
    elsif path.end_with?(".lkb1")
      Format::LKB1.load(path).program
    else
      raise ArgumentError, "Expected .lkt1 or .lkb1 file: #{path}"
    end
  end

  # Load a builder from DSL source file
  #
  # @param path [String] path to DSL source file (relative or absolute)
  # @return [Builder] builder instance
  # @raise [ArgumentError] if file doesn't return Builder instance
  #
  # @example Load from relative path
  #   LexerKit.load_builder("examples/languages/json.rb")
  #
  # @example Load from absolute path
  #   LexerKit.load_builder("/path/to/json.rb")
  def self.load_builder(path)
    # Expand relative/absolute paths from current directory
    path = File.expand_path(path)

    raise ArgumentError, "Builder source not found: #{path}" unless File.exist?(path)

    content = File.read(path)
    result = eval(content, TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval

    return result if result.is_a?(Builder)

    raise ArgumentError, "DSL file must return LexerKit::Builder instance"
  end
end
