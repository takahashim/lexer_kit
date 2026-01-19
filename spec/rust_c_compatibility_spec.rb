# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/lexer_kit"
require_relative "../lib/lexer_kit/rust_vm"

RSpec.describe "Rust and C VM compatibility" do
  before(:all) do
    skip "Rust extension not available" unless LexerKit::RustVM.available?
  end

  # ===========================================================================
  # Shared Examples
  # ===========================================================================

  RSpec.shared_examples "token stream compatibility" do |language, fixture|
    it "C and Rust produce identical tokens for #{language}/#{fixture}" do
      program = load_language_lexer(language).tap(&:load_native!)
      rust_program = LexerKit::RustVM::CompiledProgram.new(program)
      input = fixture == "empty" ? read_shared_fixture("empty") : read_fixture(language, fixture)

      c_tokens = collect_c_tokens(program, input)
      rust_tokens = collect_rust_tokens(rust_program, input)

      expect(rust_tokens).to eq(c_tokens), -> {
        diff_message(c_tokens, rust_tokens, input, "#{language}/#{fixture}")
      }
    end
  end

  RSpec.shared_examples "stream API compatibility" do |language, fixture|
    it "all stream APIs produce identical results for #{language}/#{fixture}" do
      program = load_language_lexer(language).tap(&:load_native!)
      rust_handle = LexerKit::IR::RustHandle.load_from_ruby(program.to_native_data)
      input = fixture == "empty" ? read_shared_fixture("empty") : read_fixture(language, fixture)

      c_lowlevel = collect_c_tokens(program, input)
      c_stream = collect_stream_tokens(program.stream(input))
      rust_fast = collect_fast_stream_tokens(rust_handle, input)

      expect(c_stream).to eq(c_lowlevel), "C stream != C lowlevel for #{language}/#{fixture}"
      expect(rust_fast).to eq(c_lowlevel), "Rust FastLexStream != C lowlevel for #{language}/#{fixture}"
    end
  end

  # ===========================================================================
  # Multi-language Matrix Tests
  # ===========================================================================

  describe "multi-language token stream compatibility" do
    CompatibilityHelpers::LANGUAGES.each do |language|
      context "for #{language}" do
        CompatibilityHelpers::FIXTURES.each do |fixture|
          include_examples "token stream compatibility", language, fixture
        end

        include_examples "token stream compatibility", language, "empty"
      end
    end
  end

  describe "multi-language stream API compatibility" do
    CompatibilityHelpers::LANGUAGES.each do |language|
      context "for #{language}" do
        CompatibilityHelpers::FIXTURES.each do |fixture|
          include_examples "stream API compatibility", language, fixture
        end
      end
    end
  end

  # ===========================================================================
  # Encoding Tests
  # ===========================================================================

  describe "encoding preservation" do
    let(:program) { load_language_lexer("json").tap(&:load_native!) }
    let(:rust_handle) { LexerKit::IR::RustHandle.load_from_ruby(program.to_native_data) }

    it "preserves UTF-8 encoding in C stream" do
      input = '{"key": "日本語"}'.encode("UTF-8")
      stream = program.stream(input)
      stream.advance until stream.text&.include?("日本語") || stream.eof?
      expect(stream.text.encoding).to eq(Encoding::UTF_8) unless stream.eof?
    end

    it "preserves UTF-8 encoding in Rust FastLexStream" do
      input = '{"key": "日本語"}'.encode("UTF-8")
      stream = rust_handle.create_fast_stream(input)
      stream.advance until stream.text_from(input)&.include?("日本語") || stream.eof?
      expect(stream.text_from(input).encoding).to eq(Encoding::UTF_8) unless stream.eof?
    end

    it "preserves ASCII-8BIT encoding in C stream" do
      input = '{"key": "hello"}'.b
      stream = program.stream(input)
      expect(stream.text.encoding).to eq(Encoding::ASCII_8BIT)
    end

    it "preserves ASCII-8BIT encoding in Rust FastLexStream" do
      input = '{"key": "hello"}'.b
      stream = rust_handle.create_fast_stream(input)
      expect(stream.text_from(input).encoding).to eq(Encoding::ASCII_8BIT)
    end
  end

  # ===========================================================================
  # Exception Type Tests
  # ===========================================================================

  describe "exception compatibility" do
    let(:program) { load_language_lexer("json").tap(&:load_native!) }
    let(:rust_handle) { LexerKit::IR::RustHandle.load_from_ruby(program.to_native_data) }

    it "C stream raises ArgumentError for negative peek offset" do
      stream = program.stream('{"key": "value"}')
      expect { stream.peek_token_id(-1) }.to raise_error(ArgumentError)
    end

    it "Rust FastLexStream raises ArgumentError for negative peek offset" do
      stream = rust_handle.create_fast_stream('{"key": "value"}')
      expect { stream.peek_token_id(-1) }.to raise_error(ArgumentError)
    end
  end

  # ===========================================================================
  # JSON-specific Comprehensive Tests (backward compatibility)
  # ===========================================================================

  describe "JSON lexer comprehensive tests" do
    let(:json_lexer) do
      LexerKit.build do
        token :LBRACE,   "{"
        token :RBRACE,   "}"
        token :LBRACKET, "["
        token :RBRACKET, "]"
        token :COLON,    ":"
        token :COMMA,    ","
        token :TRUE,     "true"
        token :FALSE,    "false"
        token :NULL,     "null"
        token :STRING,   /"(?:[^"\\]|\\.)*"/
        token :NUMBER,   /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/
        token :WHITESPACE, /[ \t\r\n]+/, skip: true
        error :INVALID
      end.compile.tap(&:load_native!)
    end

    let(:rust_lexer) { LexerKit::RustVM::CompiledProgram.new(json_lexer) }

    def c_tokens(lexer, input)
      tokens = []
      lexer.lowlevel_each(input) { |tok, start, len| tokens << [tok, start, len] }
      tokens
    end

    def rust_tokens(lexer, input)
      lexer.lex_all(input)
    end

    def compare_implementations(input, description: nil)
      c = c_tokens(json_lexer, input)
      rust = rust_tokens(rust_lexer, input)

      expect(rust).to eq(c), -> {
        diff_message(c, rust, input, description)
      }
    end

    describe "basic JSON inputs" do
      it "handles empty object" do
        compare_implementations("{}")
      end

      it "handles empty array" do
        compare_implementations("[]")
      end

      it "handles simple object" do
        compare_implementations('{"key": "value"}')
      end

      it "handles nested structures" do
        compare_implementations('{"a": {"b": [1, 2, 3]}}')
      end

      it "handles all value types" do
        compare_implementations('{"str": "hello", "num": 42, "float": 3.14, "bool": true, "nil": null}')
      end
    end

    describe "string edge cases" do
      it "handles empty string" do
        compare_implementations('{"": ""}')
      end

      it "handles escaped quotes" do
        compare_implementations('{"key": "value with \\"quotes\\""}')
      end

      it "handles escaped backslash" do
        compare_implementations('{"path": "C:\\\\Users\\\\test"}')
      end

      it "handles unicode" do
        compare_implementations('{"japanese": "日本語", "emoji": "🎉"}')
      end

      it "handles newlines in strings" do
        compare_implementations('{"multiline": "line1\\nline2"}')
      end
    end

    describe "number edge cases" do
      it "handles zero" do
        compare_implementations("[0]")
      end

      it "handles negative numbers" do
        compare_implementations("[-42, -3.14]")
      end

      it "handles scientific notation" do
        compare_implementations("[1e10, 1E-5, 1.5e+3]")
      end

      it "handles large numbers" do
        compare_implementations("[99999999999999999999]")
      end
    end

    describe "whitespace handling" do
      it "handles no whitespace" do
        compare_implementations('{"a":1,"b":2}')
      end

      it "handles lots of whitespace" do
        compare_implementations("{\n  \"a\" :  1  ,\n  \"b\" :  2\n}")
      end

      it "handles tabs" do
        compare_implementations("{\t\"a\":\t1\t}")
      end
    end

    describe "large inputs" do
      it "handles 100 items" do
        input = "{" + (0...100).map { |i| "\"key#{i}\": #{i}" }.join(", ") + "}"
        compare_implementations(input, description: "100 items")
      end

      it "handles 1000 items" do
        input = "{" + (0...1000).map { |i| "\"key#{i}\": #{i}" }.join(", ") + "}"
        compare_implementations(input, description: "1000 items")
      end

      it "handles deeply nested" do
        input = "[" * 50 + "1" + "]" * 50
        compare_implementations(input, description: "50 levels deep")
      end
    end

    describe "edge cases" do
      it "handles empty input" do
        compare_implementations("")
      end

      it "handles whitespace only" do
        compare_implementations("   \n\t  ")
      end

      it "handles single token" do
        compare_implementations("null")
      end
    end

    describe "stream API compatibility" do
      let(:rust_handle) do
        LexerKit::IR::RustHandle.load_from_ruby(json_lexer.to_native_data)
      end

      it "C stream matches C lowlevel_each" do
        input = '{"key": [1, 2, 3]}'
        lowlevel = c_tokens(json_lexer, input)
        stream = collect_stream_tokens(json_lexer.stream(input))
        expect(stream).to eq(lowlevel)
      end

      it "Rust FastLexStream matches Rust lex_all" do
        input = '{"key": [1, 2, 3]}'
        lex_all = rust_tokens(rust_lexer, input)
        fast = collect_fast_stream_tokens(rust_handle, input)
        expect(fast).to eq(lex_all)
      end

      it "all APIs produce identical results" do
        input = '{"nested": {"array": [1, "two", true, null]}}'

        c_lowlevel = c_tokens(json_lexer, input)
        c_stream = collect_stream_tokens(json_lexer.stream(input))
        rust_all = rust_tokens(rust_lexer, input)
        rust_fast = collect_fast_stream_tokens(rust_handle, input)

        expect(c_stream).to eq(c_lowlevel), "C stream != C lowlevel"
        expect(rust_all).to eq(c_lowlevel), "Rust lex_all != C lowlevel"
        expect(rust_fast).to eq(c_lowlevel), "Rust FastLexStream != C lowlevel"
      end
    end
  end
end
