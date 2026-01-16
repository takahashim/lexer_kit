# frozen_string_literal: true

require_relative "lexer_kit/version"
require_relative "lexer_kit/core"      # Load first (errors depend on Core::Source, Core::Diagnostic)
require_relative "lexer_kit/errors"    # Load after core
require_relative "lexer_kit/ir"
require_relative "lexer_kit/dfa"
require_relative "lexer_kit/builder"
require_relative "lexer_kit/generator"
require_relative "lexer_kit/lkb1"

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

  # Load a lexer by name
  #
  # By default, looks for the file in the same directory as the caller.
  # Use dir: to specify a relative path from the caller's directory.
  #
  # @param name [String] lexer filename (e.g., "json.lkt1")
  # @param dir [String, nil] relative directory from caller's location
  # @return [IR::CompiledProgram] compiled lexer program
  # @raise [ArgumentError] if file not found or absolute path given
  #
  # @example Load from same directory
  #   LexerKit.load_lexer("json.lkt1")
  #
  # @example Load from relative directory
  #   LexerKit.load_lexer("json.lkt1", dir: "lexers")
  #   LexerKit.load_lexer("json.lkt1", dir: "../../data/lexers")
  def self.load_lexer(name, dir: nil)
    caller_loc = caller_locations(1, 1).first
    caller_path = caller_loc&.path

    # eval等で実ファイルがない場合はdir:必須
    if caller_path.nil? || caller_path.start_with?("(") || !File.exist?(caller_path)
      raise ArgumentError, "Cannot auto-detect directory from eval context. Use dir: parameter." if dir.nil?

      # dir: が指定されていればカレントディレクトリからの相対パスとして扱う
      caller_dir = Dir.pwd
    else
      caller_dir = File.dirname(caller_path)
    end

    if dir
      raise ArgumentError, "Absolute path not allowed: #{dir}" if dir.start_with?("/")

      dir = File.expand_path(dir, caller_dir)
    else
      dir = caller_dir
    end

    path = File.join(dir, name)
    raise ArgumentError, "Lexer not found: #{path}" unless File.exist?(path)

    Core.load_lkt(path)
  end

  # Load a builder from DSL source file
  #
  # @param path [String] path to DSL source file (.rb)
  # @return [Builder] builder instance
  # @raise [ArgumentError] if file doesn't return Builder instance
  #
  # @example Load builder from source
  #   builder = LexerKit.load_builder("examples/languages/json.rb")
  #   lexer = builder.compile
  def self.load_builder(path)
    content = File.read(path)
    result = eval(content, TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval

    return result if result.is_a?(Builder)

    raise ArgumentError, "DSL file must return LexerKit::Builder instance"
  end
end
