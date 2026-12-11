# frozen_string_literal: true

require "lexer_kit"

RSpec.describe "LexerKit.utf8_range" do
  describe "valid UTF-8 matching" do
    let(:lexer) do
      LexerKit.build do
        token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")
        token :WS, /[ \t\n]+/, skip: true
      end.compile
    end

    def tokenize(input)
      tokens = []
      lexer.lowlevel_each(input) do |tok, start, len|
        tokens << [lexer.token_name(tok), input.byteslice(start, len)]
      end
      tokens
    end

    it "matches hiragana characters" do
      tokens = tokenize("あいう")
      expect(tokens).to eq([
        [:HIRAGANA, "あ"],
        [:HIRAGANA, "い"],
        [:HIRAGANA, "う"]
      ])
    end

    it "matches characters at range boundaries" do
      tokens = tokenize("ぁん")
      expect(tokens).to eq([
        [:HIRAGANA, "ぁ"],
        [:HIRAGANA, "ん"]
      ])
    end

    it "does not match characters outside range" do
      tokens = tokenize("アイウ")
      expect(tokens.map(&:first)).to all(eq(:INVALID))
    end
  end

  describe "invalid UTF-8 handling" do
    let(:lexer) do
      LexerKit.build do
        token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")
      end.compile
    end

    def tokenize(input)
      tokens = []
      lexer.lowlevel_each(input.b) do |tok, start, len|
        tokens << [lexer.token_name(tok), input.byteslice(start, len).bytes]
      end
      tokens
    end

    it "emits error tokens for invalid continuation byte" do
      # E3 81 FF - starts like hiragana but has invalid continuation byte
      input = "\xE3\x81\xFF"
      tokens = tokenize(input)

      expect(tokens).to eq([
        [:INVALID, [0xE3]],
        [:INVALID, [0x81]],
        [:INVALID, [0xFF]]
      ])
    end

    it "emits error tokens for overlong encoding" do
      # C0 AF - overlong encoding (invalid UTF-8)
      input = "\xC0\xAF"
      tokens = tokenize(input)

      expect(tokens).to eq([
        [:INVALID, [0xC0]],
        [:INVALID, [0xAF]]
      ])
    end

    it "emits error tokens for truncated sequence" do
      # E3 alone - incomplete 3-byte sequence
      input = "\xE3"
      tokens = tokenize(input)

      expect(tokens).to eq([
        [:INVALID, [0xE3]]
      ])
    end

    it "handles mixed valid and invalid UTF-8" do
      # あ (valid) + E3 81 FF (invalid) + い (valid)
      input = "\xE3\x81\x82\xE3\x81\xFF\xE3\x81\x84"
      tokens = tokenize(input)

      expect(tokens).to eq([
        [:HIRAGANA, [0xE3, 0x81, 0x82]],
        [:INVALID, [0xE3]],
        [:INVALID, [0x81]],
        [:INVALID, [0xFF]],
        [:HIRAGANA, [0xE3, 0x81, 0x84]]
      ])
    end

    it "handles standalone invalid bytes" do
      input = "\xFF\xFE"
      tokens = tokenize(input)

      expect(tokens).to eq([
        [:INVALID, [0xFF]],
        [:INVALID, [0xFE]]
      ])
    end
  end

  describe "multiple ranges" do
    let(:lexer) do
      LexerKit.build do
        token :JP_CHAR, LexerKit.utf8_range("ぁ".."ん", "ァ".."ヶ")
      end.compile
    end

    def tokenize(input)
      tokens = []
      lexer.lowlevel_each(input) do |tok, start, len|
        tokens << [lexer.token_name(tok), input.byteslice(start, len)]
      end
      tokens
    end

    it "matches characters from multiple ranges" do
      tokens = tokenize("あアいイ")
      expect(tokens).to eq([
        [:JP_CHAR, "あ"],
        [:JP_CHAR, "ア"],
        [:JP_CHAR, "い"],
        [:JP_CHAR, "イ"]
      ])
    end
  end

  describe "codepoint range" do
    let(:lexer) do
      LexerKit.build do
        # CJK Unified Ideographs (common kanji)
        token :CJK, LexerKit.utf8_range(0x4E00..0x4E10)
      end.compile
    end

    def tokenize(input)
      tokens = []
      lexer.lowlevel_each(input) do |tok, start, len|
        tokens << [lexer.token_name(tok), input.byteslice(start, len)]
      end
      tokens
    end

    it "matches characters in codepoint range" do
      # U+4E00 = 一, U+4E09 = 三
      tokens = tokenize("一三")
      expect(tokens.map(&:first)).to all(eq(:CJK))
    end
  end

  describe "invalid ranges" do
    it "rejects a reversed range with BuildError" do
      expect { LexerKit.utf8_range("ん".."あ") }
        .to raise_error(LexerKit::BuildError, /reversed/)
      expect { LexerKit.utf8_range(0x42..0x41) }
        .to raise_error(LexerKit::BuildError, /reversed/)
    end

    it "rejects an exclusive range with BuildError" do
      expect { LexerKit.utf8_range("a"..."z") }
        .to raise_error(LexerKit::BuildError, /exclusive/)
    end

    it "rejects a multi-character endpoint with BuildError" do
      expect { LexerKit.utf8_range("ab".."cd") }
        .to raise_error(LexerKit::BuildError, /single character/)
    end

    it "rejects ranges that contain no scalar value with BuildError" do
      expect { LexerKit.utf8_range(0x110000..0x110001) }
        .to raise_error(LexerKit::BuildError, /no Unicode scalar value/)
      expect { LexerKit.utf8_range(0xD800..0xDFFF) }
        .to raise_error(LexerKit::BuildError, /no Unicode scalar value/)
      expect { LexerKit.utf8_range }
        .to raise_error(LexerKit::BuildError, /no Unicode scalar value/)
    end

    it "clips endpoints outside the scalar range" do
      lexer = LexerKit.build do
        token :TOP, LexerKit.utf8_range(0x10FFFE..0x110000)
        token :LOW, LexerKit.utf8_range(-1..0x41)
      end.compile
      input = "#{[0x10FFFE].pack('U')}A"
      expect(lexer.tokenize(input).map { |t| [t.name, t.text] })
        .to eq([[:TOP, [0x10FFFE].pack("U")], [:LOW, "A"]])
    end

    it "keeps the scalar part of a range that overlaps surrogates" do
      lexer = LexerKit.build do
        token :SCALAR, LexerKit.utf8_range(0xD800..0xE000)
      end.compile
      expect(lexer.tokenize("\uE000").map(&:name)).to eq([:SCALAR])
    end
  end
end
