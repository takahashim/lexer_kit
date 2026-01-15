# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::IR::KeywordTable do
  # Helper method to build KeywordTable instances
  def build_keyword_table(base_token_id:, keywords:)
    LexerKit::IR::KeywordTable.new(base_token_id: base_token_id, keywords: keywords)
  end

  describe "initialization" do
    it "creates KeywordTable with base_token_id and keywords" do
      table = build_keyword_table(base_token_id: 5, keywords: { "if" => 10, "else" => 11 })

      expect(table.base_token_id).to eq(5)
      expect(table.keywords).to eq({ "if" => 10, "else" => 11 })
    end

    it "freezes keywords hash to prevent mutation" do
      table = build_keyword_table(base_token_id: 1, keywords: { "test" => 5 })

      expect(table.keywords).to be_frozen
    end

    it "handles empty keywords hash" do
      table = build_keyword_table(base_token_id: 0, keywords: {})

      expect(table.base_token_id).to eq(0)
      expect(table.keywords).to eq({})
    end

    it "accepts large token IDs (u16 boundary: 65535)" do
      table = build_keyword_table(
        base_token_id: 65535,
        keywords: { "max" => 65535 }
      )

      expect(table.base_token_id).to eq(65535)
      expect(table.keywords["max"]).to eq(65535)
    end

    it "accepts token ID 0" do
      table = build_keyword_table(base_token_id: 0, keywords: { "zero" => 0 })

      expect(table.base_token_id).to eq(0)
      expect(table.keywords["zero"]).to eq(0)
    end

    describe "input validation" do
      it "rejects non-Hash keywords" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 1, keywords: [])
        }.to raise_error(ArgumentError, /must be a Hash/)
      end

      it "rejects empty string keywords" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 1, keywords: { "" => 10 })
        }.to raise_error(ArgumentError, /must not be empty/)
      end

      it "rejects non-String keywords" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 1, keywords: { 123 => 10 })
        }.to raise_error(ArgumentError, /must be a String/)
      end

      it "rejects negative base_token_id" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: -1, keywords: {})
        }.to raise_error(ArgumentError, /16-bit unsigned integer/)
      end

      it "rejects base_token_id > 65535" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 65536, keywords: {})
        }.to raise_error(ArgumentError, /16-bit unsigned integer/)
      end

      it "rejects non-Integer base_token_id" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: "1", keywords: {})
        }.to raise_error(ArgumentError, /16-bit unsigned integer/)
      end

      it "rejects negative token_id" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 1, keywords: { "if" => -1 })
        }.to raise_error(ArgumentError, /16-bit unsigned integer/)
      end

      it "rejects token_id > 65535" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 1, keywords: { "if" => 65536 })
        }.to raise_error(ArgumentError, /16-bit unsigned integer/)
      end

      it "rejects non-Integer token_id" do
        expect {
          LexerKit::IR::KeywordTable.new(base_token_id: 1, keywords: { "if" => "10" })
        }.to raise_error(ArgumentError, /16-bit unsigned integer/)
      end
    end
  end


  describe "binary serialization" do
    describe "#to_binary" do
      it "encodes to binary string" do
        table = build_keyword_table(
          base_token_id: 5,
          keywords: { "if" => 10, "else" => 11 }
        )

        binary = table.to_binary

        expect(binary).to be_a(String)
        expect(binary.bytesize).to be > 0
      end

      it "includes base_token_id in header (u16, big-endian)" do
        table = build_keyword_table(base_token_id: 42, keywords: {})

        binary = table.to_binary
        base_token_id = binary.byteslice(0, 2).unpack1("S>")

        expect(base_token_id).to eq(42)
      end

      it "includes keyword_count in header (u16, big-endian)" do
        table = build_keyword_table(
          base_token_id: 1,
          keywords: { "a" => 2, "b" => 3, "c" => 4 }
        )

        binary = table.to_binary
        keyword_count = binary.byteslice(2, 2).unpack1("S>")

        expect(keyword_count).to eq(3)
      end

      it "encodes each keyword entry correctly" do
        table = build_keyword_table(base_token_id: 1, keywords: { "test" => 42 })

        binary = table.to_binary

        # Skip header (4 bytes)
        pos = 4

        # Read key_len
        key_len = binary.byteslice(pos, 2).unpack1("S>")
        expect(key_len).to eq(4) # "test".bytesize

        # Read key
        pos += 2
        key = binary.byteslice(pos, key_len)
        expect(key).to eq("test")

        # Read token_id
        pos += key_len
        token_id = binary.byteslice(pos, 2).unpack1("S>")
        expect(token_id).to eq(42)
      end
    end

    describe ".from_binary" do
      it "decodes binary back to equivalent KeywordTable" do
        original = build_keyword_table(
          base_token_id: 5,
          keywords: { "if" => 10, "else" => 11, "while" => 12 }
        )

        binary = original.to_binary
        decoded, _bytes = LexerKit::IR::KeywordTable.from_binary(binary)

        expect(decoded.base_token_id).to eq(original.base_token_id)
        expect(decoded.keywords).to eq(original.keywords)
      end

      it "returns number of bytes consumed" do
        table = build_keyword_table(base_token_id: 1, keywords: { "test" => 5 })

        binary = table.to_binary
        _decoded, consumed = LexerKit::IR::KeywordTable.from_binary(binary)

        expect(consumed).to eq(binary.bytesize)
      end

      it "allows extra trailing data" do
        table = build_keyword_table(base_token_id: 1, keywords: { "a" => 2 })

        binary = table.to_binary + "extra_data"
        decoded, consumed = LexerKit::IR::KeywordTable.from_binary(binary)

        expect(decoded.keywords).to eq({ "a" => 2 })
        expect(consumed).to eq(binary.bytesize - "extra_data".bytesize)
      end
    end

    describe "round-trip encoding" do
      it "preserves all data through encode/decode cycle" do
        test_cases = [
          { base_token_id: 0, keywords: {} },
          { base_token_id: 1, keywords: { "if" => 10 } },
          { base_token_id: 5, keywords: { "if" => 10, "else" => 11, "while" => 12 } },
          { base_token_id: 1, keywords: { "もし" => 10, "なら" => 11 } },
          { base_token_id: 65535, keywords: { "max" => 65535 } }
        ]

        test_cases.each do |test_case|
          original = build_keyword_table(**test_case)
          binary = original.to_binary
          decoded, _bytes = LexerKit::IR::KeywordTable.from_binary(binary)

          expect(decoded.base_token_id).to eq(original.base_token_id)
          expect(decoded.keywords).to eq(original.keywords)
        end
      end
    end
  end

  describe "#to_native_format" do
    it "returns hash with required C extension fields" do
      table = build_keyword_table(
        base_token_id: 5,
        keywords: { "if" => 10, "else" => 11 }
      )

      native = table.to_native_format

      expect(native).to be_a(Hash)
      expect(native).to have_key(:base_token_id)
      expect(native).to have_key(:keywords)
    end

    it "includes base_token_id as Integer" do
      table = build_keyword_table(base_token_id: 42, keywords: {})

      native = table.to_native_format

      expect(native[:base_token_id]).to eq(42)
      expect(native[:base_token_id]).to be_a(Integer)
    end

    it "converts keywords to array of [bytestring, token_id] tuples" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "if" => 10, "else" => 11 }
      )

      native = table.to_native_format

      expect(native[:keywords]).to be_a(Array)
      expect(native[:keywords].size).to eq(2)

      # Check that all elements are [String, Integer] tuples
      native[:keywords].each do |entry|
        expect(entry).to be_a(Array)
        expect(entry.size).to eq(2)
        expect(entry[0]).to be_a(String)
        expect(entry[1]).to be_a(Integer)
      end
    end

    it "converts keyword strings to binary encoding (.b)" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "test" => 5 }
      )

      native = table.to_native_format
      keyword_entry = native[:keywords].first

      expect(keyword_entry[0]).to eq("test".b)
      expect(keyword_entry[0].encoding).to eq(Encoding::ASCII_8BIT)
    end

    it "handles empty keywords table" do
      table = build_keyword_table(base_token_id: 1, keywords: {})

      native = table.to_native_format

      expect(native[:base_token_id]).to eq(1)
      expect(native[:keywords]).to eq([])
    end

    it "handles Unicode keywords with binary conversion" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "もし" => 10, "なら" => 11 }
      )

      native = table.to_native_format

      # Unicode strings should be converted to binary
      native[:keywords].each do |keyword_str, _token_id|
        expect(keyword_str.encoding).to eq(Encoding::ASCII_8BIT)
      end

      # Check content preservation
      keyword_map = native[:keywords].to_h
      expect(keyword_map["もし".b]).to eq(10)
      expect(keyword_map["なら".b]).to eq(11)
    end

    it "handles large keyword tables (1000 entries)" do
      keywords = (1..1000).to_h { |i| ["keyword#{i}", i + 100] }
      table = build_keyword_table(base_token_id: 1, keywords: keywords)

      native = table.to_native_format

      expect(native[:keywords].size).to eq(1000)
      expect(native[:keywords][499][0]).to eq("keyword500".b)
      expect(native[:keywords][499][1]).to eq(600)
    end
  end

  describe "VM.keyword_lookup integration" do
    it "returns keyword token ID on match" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "if" => 10, "else" => 11, "while" => 12 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "if")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "else")).to eq(11)
      expect(LexerKit::VM.keyword_lookup(table, "while")).to eq(12)
    end

    it "returns base_token_id on no match" do
      table = build_keyword_table(
        base_token_id: 5,
        keywords: { "if" => 10 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "foo")).to eq(5)
      expect(LexerKit::VM.keyword_lookup(table, "bar")).to eq(5)
    end

    it "returns base_token_id for empty string" do
      table = build_keyword_table(
        base_token_id: 3,
        keywords: { "if" => 10 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "")).to eq(3)
    end

    it "is case-sensitive" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "IF" => 10 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "IF")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "if")).to eq(1)
      expect(LexerKit::VM.keyword_lookup(table, "If")).to eq(1)
    end

    it "handles Unicode keywords" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "もし" => 10, "なら" => 11 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "もし")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "なら")).to eq(11)
      expect(LexerKit::VM.keyword_lookup(table, "あ")).to eq(1)
    end

    it "handles special character keywords" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "<<" => 10, ">>" => 11, "&&" => 12, "||" => 13 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "<<")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, ">>")).to eq(11)
      expect(LexerKit::VM.keyword_lookup(table, "&&")).to eq(12)
      expect(LexerKit::VM.keyword_lookup(table, "||")).to eq(13)
    end

    it "does not match partial strings" do
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { "if" => 10 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "i")).to eq(1)
      expect(LexerKit::VM.keyword_lookup(table, "iffy")).to eq(1)
    end

    it "handles very long keywords" do
      long_keyword = "a" * 1000
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { long_keyword => 42 }
      )

      expect(LexerKit::VM.keyword_lookup(table, long_keyword)).to eq(42)
    end
  end

  describe "edge cases" do
    it "handles empty keywords table" do
      table = build_keyword_table(base_token_id: 1, keywords: {})

      expect(LexerKit::VM.keyword_lookup(table, "anything")).to eq(1)
    end

    it "handles large keyword tables (1000 entries)" do
      keywords = (1..1000).to_h { |i| ["keyword#{i}", i + 100] }
      table = build_keyword_table(base_token_id: 1, keywords: keywords)

      expect(LexerKit::VM.keyword_lookup(table, "keyword500")).to eq(600)
      expect(LexerKit::VM.keyword_lookup(table, "keyword1")).to eq(101)
      expect(LexerKit::VM.keyword_lookup(table, "keyword1000")).to eq(1100)
      expect(LexerKit::VM.keyword_lookup(table, "notfound")).to eq(1)
    end

    it "handles token_id boundary values (0 and 65535)" do
      table = build_keyword_table(
        base_token_id: 0,
        keywords: { "zero" => 0, "max" => 65535 }
      )

      expect(LexerKit::VM.keyword_lookup(table, "zero")).to eq(0)
      expect(LexerKit::VM.keyword_lookup(table, "max")).to eq(65535)
    end

    it "handles keywords with null bytes" do
      # Null bytes in keywords - unusual but should work
      keyword_with_null = "test\x00key"
      table = build_keyword_table(
        base_token_id: 1,
        keywords: { keyword_with_null => 42 }
      )

      expect(LexerKit::VM.keyword_lookup(table, keyword_with_null)).to eq(42)
    end
  end

  describe "error handling" do
    it "handles truncated binary data (incomplete header)" do
      # Only 1 byte instead of 4 for header
      truncated = "\x00"

      expect {
        LexerKit::IR::KeywordTable.from_binary(truncated)
      }.to raise_error(LexerKit::InvalidBinaryError, /too short/)
    end

    it "handles truncated binary data (incomplete keyword entry)" do
      # Valid header but truncated keyword entry
      binary = [1, 0].pack("S>S>") # base_token_id=1, keyword_count=0... but then cut off

      # This should work because keyword_count is 0
      decoded, _bytes = LexerKit::IR::KeywordTable.from_binary(binary)
      expect(decoded.keywords).to eq({})

      # Now with keyword_count=1 but no data
      binary_truncated = [1, 1].pack("S>S>")
      expect {
        LexerKit::IR::KeywordTable.from_binary(binary_truncated)
      }.to raise_error(LexerKit::InvalidBinaryError, /end of data/)
    end

    it "handles corrupted header (invalid keyword_count)" do
      # Header with keyword_count that exceeds available data
      binary = [1, 100].pack("S>S>") + "short"

      expect {
        LexerKit::IR::KeywordTable.from_binary(binary)
      }.to raise_error(LexerKit::InvalidBinaryError)
    end
  end
end
