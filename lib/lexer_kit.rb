# frozen_string_literal: true

require_relative "lexer_kit/version"
require_relative "lexer_kit/core"      # Load first (errors depend on Core::Source, Core::Diagnostic)
require_relative "lexer_kit/errors"    # Load after core
require_relative "lexer_kit/ir"
require_relative "lexer_kit/dfa"
require_relative "lexer_kit/builder"
require_relative "lexer_kit/format"

# Load Trie class (for testing and internal use)
require_relative "lexer_kit/trie"

# Try to load Rust extension
lexer_kit_load_errors = []
begin
  begin
    # Precompiled gems ship one binary per Ruby minor version
    require "lexer_kit_rust/#{RUBY_VERSION[/\d+\.\d+/]}/lexer_kit_rust"
  rescue LoadError => e
    lexer_kit_load_errors << e.message
    require "lexer_kit_rust/lexer_kit_rust"
  end
  LEXER_KIT_NATIVE = true

  # Runner wraps LexStream (defined in Rust) with high-level methods
  require_relative "lexer_kit/runner"
rescue LoadError => e
  lexer_kit_load_errors << e.message
  LEXER_KIT_NATIVE = false
end
# Why the extension did not load, for NativeExtensionError
LEXER_KIT_NATIVE_LOAD_ERROR = (lexer_kit_load_errors.join("; ") unless LEXER_KIT_NATIVE)

module LexerKit
  # Reserved token IDs
  # 0:   Internal sentinel (never emitted)
  # 1:   INVALID (error token)
  # 2-7: Reserved for future use
  # 8+:  User-defined tokens
  #
  # Note: The VM only emits tokens with valid IDs:
  # - INVALID_TOKEN_ID (1) for error tokens
  # - User tokens (>= FIRST_USER_TOKEN_ID)
  # Tokens with sentinel/reserved IDs (0, 2-7) or zero length are filtered out.
  RESERVED_TOKEN_ID = 0
  INVALID_TOKEN_ID = 1
  FIRST_USER_TOKEN_ID = 8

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
  # - A reversed range, and ranges that contain no Unicode scalar value
  #   (outside 0..0x10FFFF, or only surrogates), raise BuildError.
  #   Endpoints outside the scalar range are clipped to it.
  def self.utf8_range(*ranges)
    require_relative "lexer_kit/dfa/utf8_range_pattern"
    location = caller_locations(1, 1).first
    parsed = ranges.map { |range| parse_range_codepoints(range, location) }
    unless parsed.any? { |start_cp, end_cp| range_includes_scalar?(start_cp, end_cp) }
      raise BuildError.from_location(location,
                                     "utf8_range matches no Unicode scalar value: " \
                                     "every range covers only codepoints outside 0..0x10FFFF or surrogates")
    end

    DFA::Utf8RangePattern.new(parsed)
  end

  def self.parse_range_codepoints(range, location)
    if range.is_a?(Range)
      if range.exclude_end?
        raise BuildError.from_location(location, "utf8_range does not support exclusive ranges")
      end

      start_cp = range.begin.is_a?(Integer) ? range.begin : single_char_ord(range.begin.to_s, location)
      end_cp = range.end.is_a?(Integer) ? range.end : single_char_ord(range.end.to_s, location)
      if start_cp > end_cp
        raise BuildError.from_location(location,
                                       "utf8_range range #{range.inspect} is reversed: " \
                                       "start #{start_cp} is greater than end #{end_cp}")
      end

      return [start_cp, end_cp]
    end

    str = range.to_s

    cp = single_char_ord(str, location)
    [cp, cp]
  end

  def self.single_char_ord(str, location)
    unless str.length == 1
      raise BuildError.from_location(location, "utf8_range expects a single character, got #{str.inspect}")
    end

    str.ord
  end

  # Whether [start_cp, end_cp], clipped to 0..0x10FFFF, contains a codepoint that is not a surrogate.
  def self.range_includes_scalar?(start_cp, end_cp)
    lo = [start_cp, 0].max
    hi = [end_cp, 0x10FFFF].min
    return false if lo > hi
    return true if hi < 0xD800 || lo > 0xDFFF

    lo < 0xD800 || hi > 0xDFFF
  end

  private_class_method :parse_range_codepoints
  private_class_method :single_char_ord
  private_class_method :range_includes_scalar?

  # Check if native Rust extension is available
  # @return [Boolean]
  def self.native?
    LEXER_KIT_NATIVE
  end

  # @raise [NativeExtensionError] with the reason the extension did not load
  # @api private
  def self.require_native!
    return if LEXER_KIT_NATIVE

    raise NativeExtensionError, "Rust extension not loaded: #{LEXER_KIT_NATIVE_LOAD_ERROR}"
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
