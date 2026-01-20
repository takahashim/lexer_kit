# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::LexStream do
  before(:all) do
    skip "Native extension not available" unless LexerKit.native?
  end

  let(:program) do
    LexerKit.build do
      token :NUMBER, /\d+/
      token :WORD, /[a-z]+/
      token :PLUS, "+"
      token :WHITESPACE, /\s+/, skip: true
      error :INVALID
    end.compile.load_native!
  end

  describe "basic traversal" do
    it "initializes with program and input" do
      s = program.stream("123 abc")
      # Check for stream interface, not specific class
      expect(s).to respond_to(:advance, :eof?, :token_id, :token_name, :start, :len, :text)
      expect(s.eof?).to be false
    end

    it "traverses tokens with advance" do
      s = program.stream("123 abc")

      expect(s.token_id).to eq(program.token_id(:NUMBER))
      expect(s.token_name).to eq(:NUMBER)
      expect(s.start).to eq(0)
      expect(s.len).to eq(3)
      expect(s.text).to eq("123")

      s.advance
      expect(s.token_id).to eq(program.token_id(:WORD))
      expect(s.token_name).to eq(:WORD)
      expect(s.start).to eq(4)
      expect(s.len).to eq(3)
      expect(s.text).to eq("abc")

      s.advance
      expect(s.eof?).to be true
    end

    it "returns nil for token accessors at EOF" do
      s = program.stream("123")
      s.advance

      expect(s.eof?).to be true
      expect(s.token_id).to be_nil
      expect(s.token_name).to be_nil
      expect(s.start).to be_nil
      expect(s.len).to be_nil
      expect(s.text).to be_nil
    end

    it "handles advance at EOF gracefully (no overflow)" do
      s = program.stream("123")
      s.advance

      expect(s.eof?).to be true
      s.advance # Should not crash
      expect(s.eof?).to be true
    end

    it "skips whitespace tokens automatically" do
      s = program.stream("123  abc") # 2 spaces (skip token)

      expect(s.token_name).to eq(:NUMBER)
      s.advance
      expect(s.token_name).to eq(:WORD)
    end

    it "handles consecutive non-skip tokens" do
      s = program.stream("123+456")

      expect(s.token_name).to eq(:NUMBER)
      expect(s.text).to eq("123")

      s.advance
      expect(s.token_name).to eq(:PLUS)
      expect(s.text).to eq("+")

      s.advance
      expect(s.token_name).to eq(:NUMBER)
      expect(s.text).to eq("456")
    end

    it "maintains position after multiple advances" do
      s = program.stream("1 2 3")
      positions = []

      until s.eof?
        positions << s.start
        s.advance
      end

      expect(positions).to eq([0, 2, 4])
    end

    it "returns self from advance for chaining" do
      s = program.stream("123 abc")
      result = s.advance

      expect(result).to eq(s)
    end
  end

  describe "peek methods" do
    describe "peek_token_id" do
      it "peeks next token with default n=1" do
        s = program.stream("123 abc 456")
        expect(s.peek_token_id).to eq(program.token_id(:WORD))
        expect(s.peek_token_id(1)).to eq(program.token_id(:WORD))
      end

      it "peeks multiple tokens ahead with n>1" do
        s = program.stream("123 abc 456")
        expect(s.peek_token_id(2)).to eq(program.token_id(:NUMBER))
      end

      it "returns nil when peeking beyond EOF" do
        s = program.stream("123 abc")
        expect(s.peek_token_id(10)).to be_nil
      end

      it "raises ArgumentError for negative offset" do
        s = program.stream("123 abc")
        expect { s.peek_token_id(-1) }.to raise_error(ArgumentError, /non-negative/)
      end
    end

    describe "peek_token_name" do
      it "peeks next token name with default n=1" do
        s = program.stream("123 abc")
        expect(s.peek_token_name).to eq(:WORD)
      end

      it "peeks token name at offset n" do
        s = program.stream("123 abc 456")
        expect(s.peek_token_name(2)).to eq(:NUMBER)
      end

      it "returns nil when peeking beyond EOF" do
        s = program.stream("123")
        expect(s.peek_token_name(5)).to be_nil
      end

      it "raises ArgumentError for negative offset" do
        s = program.stream("123")
        expect { s.peek_token_name(-1) }.to raise_error(ArgumentError)
      end
    end

    describe "peek_start" do
      it "peeks next token start position" do
        s = program.stream("123 abc")
        expect(s.peek_start).to eq(4)
      end

      it "returns nil beyond EOF" do
        s = program.stream("123")
        expect(s.peek_start(2)).to be_nil
      end

      it "raises ArgumentError for negative offset" do
        s = program.stream("123")
        expect { s.peek_start(-1) }.to raise_error(ArgumentError)
      end
    end

    describe "peek_len" do
      it "peeks next token length" do
        s = program.stream("123 abcdef")
        expect(s.peek_len).to eq(6)
      end

      it "returns nil beyond EOF" do
        s = program.stream("123")
        expect(s.peek_len(1)).to be_nil
      end

      it "raises ArgumentError for negative offset" do
        s = program.stream("123")
        expect { s.peek_len(-1) }.to raise_error(ArgumentError)
      end
    end

    describe "peek_text" do
      it "peeks next token text" do
        s = program.stream("123 hello")
        expect(s.peek_text).to eq("hello")
      end

      it "peeks text at offset" do
        s = program.stream("123 abc 789")
        expect(s.peek_text(2)).to eq("789")
      end

      it "returns nil beyond EOF" do
        s = program.stream("123")
        expect(s.peek_text(1)).to be_nil
      end

      it "raises ArgumentError for negative offset" do
        s = program.stream("123")
        expect { s.peek_text(-1) }.to raise_error(ArgumentError)
      end
    end

    describe "peek at current position (n=0)" do
      it "allows peeking at current token with n=0" do
        s = program.stream("123 abc")
        expect(s.peek_token_id(0)).to eq(s.token_id)
        expect(s.peek_token_name(0)).to eq(s.token_name)
        expect(s.peek_start(0)).to eq(s.start)
        expect(s.peek_len(0)).to eq(s.len)
        expect(s.peek_text(0)).to eq(s.text)
      end
    end
  end

  describe "#token_name" do
    it "returns current token name without argument" do
      s = program.stream("123")
      expect(s.token_name).to eq(:NUMBER)
    end

    it "returns token name for given token ID" do
      s = program.stream("123")
      word_id = program.token_id(:WORD)
      expect(s.token_name(word_id)).to eq(:WORD)
    end

    it "returns nil at EOF without argument" do
      s = program.stream("123")
      s.advance
      expect(s.token_name).to be_nil
    end

    it "returns name for valid token ID even at EOF" do
      s = program.stream("123")
      s.advance

      number_id = program.token_id(:NUMBER)
      expect(s.token_name(number_id)).to eq(:NUMBER)
    end
  end

  describe "#error?" do
    it "detects error token without argument" do
      s = program.stream("@@@") # Invalid character
      expect(s.error?).to be true
    end

    it "checks specific token ID for error" do
      s = program.stream("123")
      invalid_id = program.token_id(:INVALID)
      expect(s.error?(invalid_id)).to be true

      number_id = program.token_id(:NUMBER)
      expect(s.error?(number_id)).to be false
    end

    it "returns false for valid tokens" do
      s = program.stream("123 abc")
      expect(s.error?).to be false
      s.advance
      expect(s.error?).to be false
    end

    it "returns false at EOF without argument" do
      s = program.stream("123")
      s.advance
      expect(s.error?).to be false
    end
  end

  describe "#make_token" do
    it "creates Core::Token with correct attributes" do
      s = program.stream("123 abc")
      token = s.make_token

      expect(token).to be_a(LexerKit::Core::Token)
      expect(token.id).to eq(program.token_id(:NUMBER))
      expect(token.name).to eq(:NUMBER)
      expect(token.start).to eq(0)
      expect(token.len).to eq(3)
      expect(token.text).to eq("123")
      expect(token.error?).to be false
    end

    it "creates token with Source integration" do
      s = program.stream("hello world")
      s.advance # Move to "world"
      token = s.make_token

      # line_col should work via Source
      expect(token.line).to eq(1)
      expect(token.col).to eq(7)
    end

    it "returns nil at EOF" do
      s = program.stream("123")
      s.advance
      expect(s.make_token).to be_nil
    end

    it "creates error token correctly" do
      s = program.stream("@@@")
      token = s.make_token

      expect(token.error?).to be true
      expect(token.name).to eq(:INVALID)
    end
  end

  describe "#line_col" do
    let(:multiline_program) do
      LexerKit.build do
        token :WORD, /[a-z]+/
        token :NEWLINE, /\n/
        error :INVALID
      end.compile.load_native!
    end

    it "returns correct line and column for single-line input" do
      s = program.stream("123 abc")
      expect(s.line_col).to eq([1, 1])

      s.advance
      expect(s.line_col).to eq([1, 5])
    end

    it "returns correct line and column for multi-line input" do
      s = multiline_program.stream("hello\nworld\nfoo")

      expect(s.line_col).to eq([1, 1])  # "hello"
      s.advance
      expect(s.line_col).to eq([1, 6])  # "\n"
      s.advance
      expect(s.line_col).to eq([2, 1])  # "world"
      s.advance
      expect(s.line_col).to eq([2, 6])  # "\n"
      s.advance
      expect(s.line_col).to eq([3, 1])  # "foo"
    end

    it "returns nil at EOF" do
      s = program.stream("123")
      s.advance
      expect(s.line_col).to be_nil
    end
  end

  describe "edge cases" do
    it "handles empty input" do
      s = program.stream("")
      expect(s.eof?).to be true
      expect(s.token_id).to be_nil
    end

    it "handles input with only skip tokens" do
      s = program.stream("   \t  ")
      expect(s.eof?).to be true
    end

    it "handles single token input" do
      s = program.stream("123")
      expect(s.eof?).to be false
      expect(s.text).to eq("123")

      s.advance
      expect(s.eof?).to be true
    end

    it "handles very long input" do
      long_input = (1..1000).to_a.join(" ")
      s = program.stream(long_input)
      count = 0

      until s.eof?
        count += 1
        s.advance
      end

      expect(count).to eq(1000)
    end

    it "handles UTF-8 multi-byte characters in error tokens" do
      s = program.stream("あいう")
      # Should create INVALID tokens
      expect(s.token_name).to eq(:INVALID)
    end

    it "preserves input encoding" do
      utf8_input = "hello世界"
      s = program.stream(utf8_input)

      # text should preserve original encoding (UTF-8)
      # Note: Error tokens for partial multi-byte characters will have invalid encoding
      # because the lexer emits INVALID tokens one byte at a time
      until s.eof?
        text = s.text
        expect(text).to be_a(String)
        expect(text.encoding).to eq(Encoding::UTF_8)
        # Only check valid_encoding? for non-error tokens
        expect(text.valid_encoding?).to be true unless s.error?
        s.advance
      end
    end
  end
end
