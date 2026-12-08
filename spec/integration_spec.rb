# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe "Integration Tests" do
  describe "JSON Lexer" do
    let(:lexer) do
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
        token :WS,       /[ \t\r\n]+/, skip: true
      end.compile
    end

    def tokenize(input)
      tokens = []
      lexer.lowlevel_each(input) do |tok, start, len|
        tokens << [lexer.token_name(tok), input.byteslice(start, len)]
      end
      tokens
    end

    it "tokenizes empty object" do
      tokens = tokenize("{}")
      expect(tokens).to eq([[:LBRACE, "{"], [:RBRACE, "}"]])
    end

    it "tokenizes simple object" do
      tokens = tokenize('{"key": "value"}')
      expect(tokens).to eq([
        [:LBRACE, "{"],
        [:STRING, '"key"'],
        [:COLON, ":"],
        [:STRING, '"value"'],
        [:RBRACE, "}"]
      ])
    end

    it "tokenizes numbers" do
      tokens = tokenize("[0, 123, -45, 3.14, 1e10, -2.5E-3]")
      numbers = tokens.select { |t| t[0] == :NUMBER }.map(&:last)
      expect(numbers).to eq(["0", "123", "-45", "3.14", "1e10", "-2.5E-3"])
    end

    it "tokenizes strings with escapes" do
      tokens = tokenize('"hello\\nworld"')
      expect(tokens).to eq([[:STRING, '"hello\\nworld"']])
    end

    it "tokenizes strings with escaped quotes" do
      tokens = tokenize('"say \\"hello\\""')
      expect(tokens).to eq([[:STRING, '"say \\"hello\\""']])
    end

    it "tokenizes booleans and null" do
      tokens = tokenize("[true, false, null]")
      expect(tokens).to eq([
        [:LBRACKET, "["],
        [:TRUE, "true"],
        [:COMMA, ","],
        [:FALSE, "false"],
        [:COMMA, ","],
        [:NULL, "null"],
        [:RBRACKET, "]"]
      ])
    end

    it "tokenizes complex JSON" do
      input = '{"name": "Alice", "age": 30, "active": true, "scores": [85, 92]}'
      tokens = tokenize(input)
      token_types = tokens.map(&:first)
      expect(token_types).to eq(%i[
        LBRACE STRING COLON STRING COMMA
        STRING COLON NUMBER COMMA
        STRING COLON TRUE COMMA
        STRING COLON LBRACKET NUMBER COMMA NUMBER RBRACKET
        RBRACE
      ])
    end
  end

  describe "GraphQL Lexer" do
    let(:lexer) do
      LexerKit.build do
        token :COMMENT,      /#[^\n]*/, skip: true
        token :WS,           /[ \t\r\n,]+/, skip: true
        token :SPREAD,       "..."
        token :LBRACE,       "{"
        token :RBRACE,       "}"
        token :LPAREN,       "("
        token :RPAREN,       ")"
        token :LBRACKET,     "["
        token :RBRACKET,     "]"
        token :COLON,        ":"
        token :BANG,         "!"
        token :DOLLAR,       "$"
        token :AT,           "@"
        token :EQ,           "="
        token :AMP,          "&"
        token :PIPE,         "|"
        token :BLOCK_STRING, /"""(?:[^"]|"[^"]|""[^"])*(?:"|"")?"""/
        token :STRING,       /"(?:[^"\\]|\\.)*"/
        token :FLOAT,        /-?(?:0|[1-9]\d*)(?:\.\d+)?[eE][+-]?\d+/
        token :FLOAT2,       /-?(?:0|[1-9]\d*)\.\d+/
        token :INT,          /-?(?:0|[1-9]\d*)/
        token :NAME,         /[_A-Za-z][_0-9A-Za-z]*/
      end.compile
    end

    def tokenize(input)
      tokens = []
      lexer.lowlevel_each(input) do |tok, start, len|
        tokens << [lexer.token_name(tok), input.byteslice(start, len)]
      end
      tokens
    end

    it "tokenizes simple query" do
      tokens = tokenize("{ user { name } }")
      expect(tokens).to eq([
        [:LBRACE, "{"],
        [:NAME, "user"],
        [:LBRACE, "{"],
        [:NAME, "name"],
        [:RBRACE, "}"],
        [:RBRACE, "}"]
      ])
    end

    it "tokenizes query with arguments" do
      tokens = tokenize("query { user(id: 123) { name } }")
      token_types = tokens.map(&:first)
      expect(token_types).to eq(%i[
        NAME LBRACE NAME LPAREN NAME COLON INT RPAREN
        LBRACE NAME RBRACE RBRACE
      ])
    end

    it "tokenizes variables" do
      tokens = tokenize("query GetUser($id: ID!) { user(id: $id) { name } }")
      dollar_tokens = tokens.select { |t| t[0] == :DOLLAR }
      expect(dollar_tokens.size).to eq(2)
    end

    it "tokenizes directives" do
      tokens = tokenize("{ user @include(if: true) { name } }")
      expect(tokens).to include([:AT, "@"])
    end

    it "tokenizes spread operator" do
      tokens = tokenize("{ ...UserFields }")
      expect(tokens).to include([:SPREAD, "..."])
    end

    it "tokenizes type definitions" do
      input = "type User { id: ID! name: String }"
      tokens = tokenize(input)
      token_types = tokens.map(&:first)
      expect(token_types).to eq(%i[
        NAME NAME LBRACE
        NAME COLON NAME BANG
        NAME COLON NAME
        RBRACE
      ])
    end

    it "tokenizes union types" do
      tokens = tokenize("union SearchResult = User | Post")
      expect(tokens).to include([:PIPE, "|"])
    end

    it "tokenizes interface implementation" do
      tokens = tokenize("type User implements Node & Entity { id: ID! }")
      expect(tokens).to include([:AMP, "&"])
    end

    describe "block strings" do
      it "tokenizes simple block string" do
        tokens = tokenize('"""hello"""')
        expect(tokens).to eq([[:BLOCK_STRING, '"""hello"""']])
      end

      it "tokenizes empty block string" do
        tokens = tokenize('""""""')
        expect(tokens).to eq([[:BLOCK_STRING, '""""""']])
      end

      it "tokenizes block string with single quote inside" do
        tokens = tokenize('"""he"llo"""')
        expect(tokens).to eq([[:BLOCK_STRING, '"""he"llo"""']])
      end

      it "tokenizes block string with double quote inside" do
        tokens = tokenize('"""he""llo"""')
        expect(tokens).to eq([[:BLOCK_STRING, '"""he""llo"""']])
      end

      it "tokenizes block string ending with single quote" do
        tokens = tokenize('"""hello""""')
        expect(tokens).to eq([[:BLOCK_STRING, '"""hello""""']])
      end

      it "tokenizes block string ending with double quote" do
        tokens = tokenize('"""hello"""""')
        expect(tokens).to eq([[:BLOCK_STRING, '"""hello"""""']])
      end

      it "tokenizes block string with newlines" do
        tokens = tokenize("\"\"\"line1\nline2\nline3\"\"\"")
        expect(tokens.size).to eq(1)
        expect(tokens[0][0]).to eq(:BLOCK_STRING)
      end

      it "tokenizes multiline block string description" do
        input = <<~GRAPHQL
          """
          This is a description
          with multiple lines
          """
          type User { id: ID! }
        GRAPHQL
        tokens = tokenize(input)
        expect(tokens[0][0]).to eq(:BLOCK_STRING)
        expect(tokens[1][0]).to eq(:NAME) # type
      end
    end

    it "tokenizes floats" do
      tokens = tokenize("[3.14, 1e10, -2.5E-3]")
      float_tokens = tokens.select { |t| [:FLOAT, :FLOAT2].include?(t[0]) }
      expect(float_tokens.map(&:last)).to eq(["3.14", "1e10", "-2.5E-3"])
    end

    it "ignores comments" do
      tokens = tokenize("{ # this is a comment\n  user }")
      expect(tokens.map(&:first)).not_to include(:COMMENT)
      expect(tokens.map(&:first)).to eq([:LBRACE, :NAME, :RBRACE])
    end
  end

  # docs/semantics.ja.md 7
  describe "the text of a token" do
    let(:program) { LexerKit.build { token :BYTE, /./ }.compile }

    it "is in the encoding of the input, from tokenize and from a stream" do
      input = "\u3042".encode("Shift_JIS")
      texts = program.tokenize(input).map(&:text)
      expect(texts.map(&:encoding).uniq).to eq([Encoding::Shift_JIS])
      expect(texts.join).to eq(input)
      expect(program.stream(input).text.encoding).to eq(Encoding::Shift_JIS)
    end

    it "is not a valid String when the token ends inside a character" do
      expect(program.tokenize("\u3042").first.text).not_to be_valid_encoding
    end
  end
end
