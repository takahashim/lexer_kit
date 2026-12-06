# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe "Native extension safety" do
  # Helper to create a valid compiled program for testing
  let(:valid_program) do
    LexerKit.build do
      token :A, "a"
      token :B, "b"
    end.compile
  end

  let(:valid_binary) { valid_program.to_binary }

  describe "loading the program binary" do
    it "loads a valid program successfully" do
      program = LexerKit.build do
        token :X, "x"
      end.compile
      expect { program.load_native! }.not_to raise_error
      expect(LexerKit.native?).to be true
    end

    it "raises error on invalid data type" do
      program = LexerKit.build do
        token :X, "x"
      end.compile
      expect { program.load_rust_native(42) }.to raise_error(TypeError)
    end

    it "rejects a malformed binary" do
      program = LexerKit.build do
        token :X, "x"
      end.compile
      expect { program.load_rust_native("not a program") }.to raise_error(ArgumentError, /invalid program binary/)
      expect { program.load_rust_native(program.to_binary.byteslice(0, 20)) }.to raise_error(ArgumentError)
      expect { program.load_rust_native("#{program.to_binary}x") }.to raise_error(ArgumentError, /trailing/)
    end
  end

  describe "VM safety" do
    context "with lexer using modes" do
      let(:mode_lexer) do
        LexerKit.build do
          token :LBRACE, "{", push: :inner
          mode :inner do
            token :CONTENT, /[^}]+/
            token :RBRACE, "}", pop: true
          end
        end.compile
      end

      it "lexes valid mode input correctly" do
        tokens = []
        mode_lexer.lowlevel_each("{hello}") do |tok, start, len|
          tokens << [mode_lexer.token_name(tok), start, len]
        end
        expect(tokens.map(&:first)).to eq([:LBRACE, :CONTENT, :RBRACE])
      end

      it "handles empty inner content" do
        tokens = []
        mode_lexer.lowlevel_each("{}") do |tok, start, len|
          tokens << [mode_lexer.token_name(tok), start, len]
        end
        expect(tokens.map(&:first)).to eq([:LBRACE, :RBRACE])
      end
    end

    context "with delimited lexer" do
      let(:delimited_lexer) do
        LexerKit.build do
          delimited :TEXT, delimiter: "{[" do
            token :IDENT, /[a-z]+/
            token :CLOSE, "]}", pop: true
          end
        end.compile
      end

      it "lexes valid template input" do
        tokens = []
        delimited_lexer.lowlevel_each("hello{[world]}") do |tok, start, len|
          tokens << [delimited_lexer.token_name(tok), start, len]
        end
        expect(tokens.map(&:first)).to include(:TEXT, :IDENT, :CLOSE)
      end

      it "handles missing delimiter" do
        tokens = []
        delimited_lexer.lowlevel_each("hello world") do |tok, start, len|
          tokens << [delimited_lexer.token_name(tok), start, len]
        end
        # Should emit TEXT token for entire input
        expect(tokens.size).to be >= 1
      end
    end

    context "with keyword lexer" do
      let(:keyword_lexer) do
        LexerKit.build do
          token :IDENT, /[a-z]+/
          keyword :IF, "if"
          keyword :ELSE, "else"
        end.compile
      end

      it "recognizes keywords" do
        tokens = []
        keyword_lexer.lowlevel_each("if else foo") do |tok, _start, _len|
          tokens << keyword_lexer.token_name(tok)
        end
        expect(tokens).to include(:IF, :ELSE, :IDENT)
      end
    end
  end

  describe "edge cases" do
    let(:simple_lexer) do
      LexerKit.build do
        token :WORD, /[a-z]+/
        token :WS, /\s+/, skip: true
      end.compile
    end

    it "handles empty input" do
      tokens = []
      simple_lexer.lowlevel_each("") { |tok, _start, _len| tokens << tok }
      expect(tokens).to eq([])
    end

    it "handles input with only whitespace (skip tokens)" do
      tokens = []
      simple_lexer.lowlevel_each("   ") { |tok, _start, _len| tokens << tok }
      expect(tokens).to eq([])
    end

    it "handles single character input" do
      tokens = []
      simple_lexer.lowlevel_each("a") do |tok, start, len|
        tokens << [simple_lexer.token_name(tok), start, len]
      end
      expect(tokens).to eq([[:WORD, 0, 1]])
    end

    it "handles UTF-8 multi-byte characters" do
      utf8_lexer = LexerKit.build do
        token :WORD, /\w+/
        token :OTHER, /[^\w]+/
      end.compile

      tokens = []
      utf8_lexer.lowlevel_each("hello世界") do |tok, start, len|
        tokens << [utf8_lexer.token_name(tok), start, len]
      end
      # Should handle the bytes correctly
      expect(tokens.size).to be >= 1
    end
  end
end
