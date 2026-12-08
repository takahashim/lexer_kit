# frozen_string_literal: true

require "lexer_kit"

RSpec.describe "Token priority" do
  describe "literal vs regex priority" do
    it "prefers literal over regex for same-length match" do
      lexer = LexerKit.build do
        token :IF,    "if"
        token :IDENT, /[a-z]+/
      end.compile

      tokens = lexer.tokenize("if")
      expect(tokens.first.name).to eq(:IF)
    end

    it "prefers regex when it matches longer (longest match)" do
      lexer = LexerKit.build do
        token :IF,    "if"
        token :IDENT, /[a-z]+/
      end.compile

      tokens = lexer.tokenize("iffy")
      expect(tokens.first.name).to eq(:IDENT)
      expect(tokens.first.text).to eq("iffy")
    end

    it "uses definition order for same-length matches" do
      lexer = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :IF,    "if"
      end.compile

      tokens = lexer.tokenize("if")
      expect(tokens.first.name).to eq(:IDENT)
    end

    it "handles multiple literals with same first byte" do
      lexer = LexerKit.build do
        token :IF,    "if"
        token :IN,    "in"
        token :IDENT, /[a-z]+/
      end.compile

      expect(lexer.tokenize("if").first.name).to eq(:IF)
      expect(lexer.tokenize("in").first.name).to eq(:IN)
      expect(lexer.tokenize("is").first.name).to eq(:IDENT)
    end

    it "prefers longer literal over shorter literal" do
      lexer = LexerKit.build do
        token :EQ,    "="
        token :EQEQ,  "=="
        token :IDENT, /[a-z]+/
      end.compile

      tokens = lexer.tokenize("==")
      expect(tokens.first.name).to eq(:EQEQ)
      expect(tokens.first.text).to eq("==")
    end

    it "uses definition order for same-length regex matches" do
      lexer = LexerKit.build do
        token :WORD, /[a-z]+/
        token :IDENT, /[a-z]+/
      end.compile

      tokens = lexer.tokenize("if")
      expect(tokens.first.name).to eq(:WORD)
    end

    it "uses definition order for same-length literal matches" do
      lexer = LexerKit.build do
        token :ALPHA, "a"
        token :A,     "a"
      end.compile

      tokens = lexer.tokenize("a")
      expect(tokens.first.name).to eq(:ALPHA)
    end

    it "matches by longest in different first-byte groups" do
      lexer = LexerKit.build do
        token :BANG, "!"
        token :BANG_BANG, "!!"
        token :IDENT, /[a-z]+/
      end.compile

      tokens = lexer.tokenize("!!")
      expect(tokens.first.name).to eq(:BANG_BANG)
      expect(tokens.first.text).to eq("!!")
    end
  end

  # docs/semantics.ja.md 4.1: a match of length 0 is no match.
  describe "a pattern that can match the empty string" do
    it "gives INVALID where it matches only the empty string" do
      program = LexerKit.build { token :A, /a*(bc)?/ }.compile
      expect(program.tokenize("bd").map { |t| [t.name, t.start, t.len] }).to eq([[:INVALID, 0, 1], [:INVALID, 1, 1]])
      expect(program.tokenize("abc").map(&:name)).to eq([:A])
    end

    it "loses to a longer match of another token" do
      program = LexerKit.build do
        token :A, /a*(bc)?/
        token :B, "b"
      end.compile
      expect(program.tokenize("bd").map(&:name)).to eq(%i[B INVALID])
    end
  end
end
