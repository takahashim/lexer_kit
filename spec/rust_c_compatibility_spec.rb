# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/lexer_kit"
require_relative "../lib/lexer_kit/rust_vm"

RSpec.describe "Rust and C VM compatibility" do
  # Skip if Rust extension is not available
  before(:all) do
    skip "Rust extension not available" unless LexerKit::RustVM.available?
  end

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

  def diff_message(c_tokens, rust_tokens, input, description)
    msg = []
    msg << "Input: #{description || input.inspect[0..100]}"
    msg << "C tokens: #{c_tokens.size}, Rust tokens: #{rust_tokens.size}"

    # Find first difference
    c_tokens.zip(rust_tokens).each_with_index do |(c, r), i|
      if c != r
        msg << "First difference at index #{i}:"
        msg << "  C:    #{c.inspect}"
        msg << "  Rust: #{r.inspect}"
        break
      end
    end

    msg.join("\n")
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
      compare_implementations('[0]')
    end

    it "handles negative numbers" do
      compare_implementations('[-42, -3.14]')
    end

    it "handles scientific notation" do
      compare_implementations('[1e10, 1E-5, 1.5e+3]')
    end

    it "handles large numbers" do
      compare_implementations('[99999999999999999999]')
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
    def stream_tokens(lexer, input)
      stream = lexer.stream(input)
      tokens = []
      until stream.eof?
        tokens << [stream.token_id, stream.start, stream.len]
        stream.advance
      end
      tokens
    end

    def fast_stream_tokens(handle, input)
      stream = handle.create_fast_stream(input)
      tokens = []
      until stream.eof?
        tokens << [stream.token_id, stream.start, stream.len]
        stream.advance
      end
      tokens
    end

    let(:rust_handle) do
      LexerKit::IR::RustHandle.load_from_ruby(json_lexer.to_native_data)
    end

    it "C stream matches C lowlevel_each" do
      input = '{"key": [1, 2, 3]}'
      lowlevel = c_tokens(json_lexer, input)
      stream = stream_tokens(json_lexer, input)
      expect(stream).to eq(lowlevel)
    end

    it "Rust FastLexStream matches Rust lex_all" do
      input = '{"key": [1, 2, 3]}'
      lex_all = rust_tokens(rust_lexer, input)
      fast = fast_stream_tokens(rust_handle, input)
      expect(fast).to eq(lex_all)
    end

    it "all APIs produce identical results" do
      input = '{"nested": {"array": [1, "two", true, null]}}'

      c_lowlevel = c_tokens(json_lexer, input)
      c_stream = stream_tokens(json_lexer, input)
      rust_all = rust_tokens(rust_lexer, input)
      rust_fast = fast_stream_tokens(rust_handle, input)

      expect(c_stream).to eq(c_lowlevel), "C stream != C lowlevel"
      expect(rust_all).to eq(c_lowlevel), "Rust lex_all != C lowlevel"
      expect(rust_fast).to eq(c_lowlevel), "Rust FastLexStream != C lowlevel"
    end
  end
end
