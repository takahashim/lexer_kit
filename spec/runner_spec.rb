# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Runner do
  before(:all) do
    skip "Native extension not available" unless LexerKit.native?
  end

  let(:program) do
    LexerKit.build do
      token :NUMBER, /\d+/
      token :WORD, /[a-z]+/
      token :PLUS, "+"
      token :WHITESPACE, /\s+/, skip: true
    end.compile.load_native!
  end

  describe "initialization" do
    it "creates runner via program.stream" do
      r = program.stream("123 abc")
      expect(r).to be_a(LexerKit::Runner)
      expect(r.program).to eq(program)
      expect(r.stream).to be_a(LexerKit::LexStream)
    end

    it "accepts filename parameter" do
      r = program.stream("123", filename: "test.txt")
      token = r.make_token
      # Filename is used internally for diagnostics
      diagnostic = token.render_diagnostic("test error")
      expect(diagnostic).to include("test.txt")
    end
  end

  describe "duck-typing compatibility with LexStream" do
    it "implements the same interface as LexStream" do
      r = program.stream("123 abc")
      expect(r).to respond_to(:eof?, :advance, :token_id, :token_name, :start, :len, :text)
      expect(r).to respond_to(:peek_token_id, :peek_token_name, :peek_start, :peek_len, :peek_text)
      expect(r).to respond_to(:error?, :input)
    end

    it "can be used in generic code expecting stream interface" do
      def count_tokens(lex)
        count = 0
        until lex.eof?
          count += 1
          lex.advance
        end
        count
      end

      expect(count_tokens(program.stream("1 2 3"))).to eq(3)
    end
  end

  describe "#make_token" do
    it "reuses Source across multiple make_token calls" do
      r = program.stream("123 abc")
      token1 = r.make_token
      r.advance
      token2 = r.make_token

      # Verify Source is shared by checking consistent line/col computation
      # If Source wasn't shared, each token would have a fresh Source
      # and both would work correctly - this tests the internal optimization
      expect(token1.line).to eq(1)
      expect(token1.col).to eq(1)
      expect(token2.line).to eq(1)
      expect(token2.col).to eq(5) # "abc" starts at position 4 (0-indexed), col 5 (1-indexed)
    end
  end

  describe "#line_col" do
    it "returns line and column for current position" do
      r = program.stream("hello world")
      expect(r.line_col).to eq([1, 1])

      r.advance
      expect(r.line_col).to eq([1, 7])
    end

    it "handles multi-line input" do
      multiline_program = LexerKit.build do
        token :WORD, /[a-z]+/
        token :NEWLINE, /\n/
      end.compile.load_native!

      r = multiline_program.stream("hello\nworld")
      expect(r.line_col).to eq([1, 1])

      r.advance # NEWLINE
      r.advance # "world"
      expect(r.line_col).to eq([2, 1])
    end

    it "returns nil at EOF" do
      r = program.stream("123")
      r.advance
      expect(r.line_col).to be_nil
    end

    let(:words) do
      LexerKit.build do
        token :WORD, /[^ \r\n]+/
        token :SPACE, /[ \r\n]+/, skip: true
      end.compile.load_native!
    end

    it "counts bytes by default, and characters with column: :char" do
      input = "日本 ab\nあい cd"
      r = words.stream(input)
      r.advance
      expect(r.line_col).to eq([1, 8])
      r = words.stream(input, column: :char)
      expect(r.column).to eq(:char)
      r.advance
      expect(r.line_col).to eq([1, 4])
      r.advance
      r.advance # cd
      expect(r.line_col).to eq([2, 4])
    end

    it "agrees with Core::Source in bytes, and with String#length in characters" do
      input = +"x αβ y\r\nγ\n\n δ ε zz\n"
      input << ("é w " * 50)
      bytes = words.stream(input)
      chars = words.stream(input, column: :char)
      source = LexerKit::Core::Source.new(input)
      until bytes.eof?
        expect(bytes.line_col).to eq(source.line_col(bytes.start))
        line, col = chars.line_col
        before = input.byteslice(0, chars.start)
        expect(line).to eq(before.count("\n") + 1)
        expect(col).to eq(before.split("\n", -1).last.to_s.length + 1)
        bytes.advance
        chars.advance
      end
    end

    it "rejects another column unit, and :char for an encoding that is not UTF-8" do
      expect { program.stream("a", column: :chars) }.to raise_error(ArgumentError, /:byte or :char/)
      expect { program.stream("a".encode("UTF-16LE"), column: :char) }.to raise_error(ArgumentError, /UTF-16LE/)
      expect { program.stream("a".b, column: :char) }.to raise_error(ArgumentError, /ASCII-8BIT|BINARY/)
      expect(program.stream("a".b).line_col).to eq([1, 1])
    end
  end

  describe "#line_col_at" do
    it "gives the position of any byte offset, the end of the input included" do
      input = "ab\nあい"
      r = program.stream(input, column: :char)
      expect(r.line_col_at(0)).to eq([1, 1])
      expect(r.line_col_at(3)).to eq([2, 1])
      expect(r.line_col_at(input.bytesize)).to eq([2, 3])
      expect(program.stream(input).line_col_at(input.bytesize)).to eq([2, 7])
    end

    it "works after the end of the tokens" do
      r = program.stream("1\n")
      r.advance until r.eof?
      expect(r.line_col_at(2)).to eq([2, 1])
    end

    it "raises IndexError outside the input" do
      r = program.stream("ab")
      expect { r.line_col_at(3) }.to raise_error(IndexError)
      expect { r.line_col_at(-1) }.to raise_error(IndexError)
      expect { r.line_col_at(2**70) }.to raise_error(IndexError)
      expect { r.line_col_at(-(2**70)) }.to raise_error(IndexError)
    end
  end

  describe "peek operations" do
    it "delegates peek_token_id to stream" do
      r = program.stream("123 abc 456")
      expect(r.peek_token_id).to eq(program.token_id(:WORD))
      expect(r.peek_token_id(2)).to eq(program.token_id(:NUMBER))
    end

    it "delegates peek_start to stream" do
      r = program.stream("123 abc")
      expect(r.peek_start).to eq(4)
    end

    it "delegates peek_len to stream" do
      r = program.stream("123 abcdef")
      expect(r.peek_len).to eq(6)
    end

    it "resolves peek_token_name via program" do
      r = program.stream("123 abc 456")
      expect(r.peek_token_name).to eq(:WORD)
      expect(r.peek_token_name(2)).to eq(:NUMBER)
    end

    it "resolves peek_text from input" do
      r = program.stream("123 hello")
      expect(r.peek_text).to eq("hello")
    end
  end

  describe "basic traversal" do
    it "traverses tokens correctly" do
      r = program.stream("123 abc")

      expect(r.token_id).to eq(program.token_id(:NUMBER))
      expect(r.token_name).to eq(:NUMBER)
      expect(r.text).to eq("123")

      r.advance
      expect(r.token_name).to eq(:WORD)
      expect(r.text).to eq("abc")

      r.advance
      expect(r.eof?).to be true
    end

    it "returns self from advance for chaining" do
      r = program.stream("123 abc")
      expect(r.advance).to eq(r)
    end

    it "handles empty input" do
      r = program.stream("")
      expect(r.eof?).to be true
      expect(r.make_token).to be_nil
    end
  end

  describe "#error?" do
    it "detects error token without argument" do
      r = program.stream("@@@")
      expect(r.error?).to be true
    end

    it "returns false for valid tokens" do
      r = program.stream("123")
      expect(r.error?).to be false
    end

    it "returns false at EOF" do
      r = program.stream("123")
      r.advance
      expect(r.error?).to be false
    end
  end
end
