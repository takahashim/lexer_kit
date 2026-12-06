# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe "Native Rust Extension" do
  it "is loaded" do
    expect(LexerKit.native?).to be true
  end

  describe "lex_native" do
    it "lexes simple tokens" do
      builder = LexerKit.build do
        token :PLUS, "+"
        token :MINUS, "-"
        token :WS, /[ \t]+/, skip: true
        token :NUM, /[0-9]+/
      end

      compiled = builder.compile
      compiled.load_native!

      tokens = []
      compiled.lowlevel_each("1 + 2 - 3") do |tok, start, len|
        tokens << [compiled.token_name(tok), start, len]
      end

      expect(tokens).to eq([
        [:NUM, 0, 1],
        [:PLUS, 2, 1],
        [:NUM, 4, 1],
        [:MINUS, 6, 1],
        [:NUM, 8, 1]
      ])
    end

    it "handles DFA patterns" do
      builder = LexerKit.build do
        token :IDENT, /[a-z][a-z0-9]*/
        token :NUMBER, /[0-9]+/
        token :WS, /[ \t\n]+/, skip: true
      end

      compiled = builder.compile
      compiled.load_native!

      tokens = []
      compiled.lowlevel_each("hello 123 world456") do |tok, start, len|
        tokens << [compiled.token_name(tok), start, len]
      end

      expect(tokens).to eq([
        [:IDENT, 0, 5],
        [:NUMBER, 6, 3],
        [:IDENT, 10, 8] # world456
      ])
    end

    it "lexes multi-character literals correctly" do
      builder = LexerKit.build do
        token :ARROW, "->"
        token :PLUS, "+"
        token :MINUS, "-"
        token :GT, ">"
        token :WS, / +/, skip: true
      end

      compiled = builder.compile

      input = "-> + - >"

      native_tokens = []
      compiled.lowlevel_each(input) { |tok, start, len| native_tokens << [compiled.token_name(tok), start, len] }

      expect(native_tokens).to eq([
        [:ARROW, 0, 2],
        [:PLUS, 3, 1],
        [:MINUS, 5, 1],
        [:GT, 7, 1]
      ])
    end
  end

  describe "performance" do
    it "handles large input" do
      builder = LexerKit.build do
        token :WORD, /[a-zA-Z]+/
        token :NUM, /[0-9]+/
        token :WS, /[ \t\n]+/, skip: true
        token :PUNCT, /[.,;:!?]/
      end

      compiled = builder.compile
      compiled.load_native!

      # Generate large input
      input = (%w[hello world 123 test 456] * 1000).join(" ")

      token_count = 0
      compiled.lowlevel_each(input) { |_tok, _start, _len| token_count += 1 }

      expect(token_count).to eq(5000)
    end
  end

  describe "frozen programs" do
    let(:binary) do
      LexerKit.build { token :A, "a" }.compile.to_binary
    end

    it "lexes a frozen program decoded from binary" do
      program = LexerKit::IR::CompiledProgram.from_binary(binary).freeze
      expect(program.tokenize("aa").map(&:name)).to eq([:A, :A])
    end

    it "lexes a program frozen before it was loaded" do
      program = LexerKit::IR::Serializer.from_binary(binary).freeze
      expect(program.tokenize("a").map(&:name)).to eq([:A])
    end
  end
end
