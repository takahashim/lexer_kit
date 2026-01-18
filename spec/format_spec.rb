# frozen_string_literal: true

require "spec_helper"
require "tempfile"
require_relative "../lib/lexer_kit"

RSpec.describe "LexerKit::Format" do
  let(:simple_program) do
    LexerKit.build do
      token :NUMBER, /[0-9]+/
      token :PLUS, /\+/
      token :WHITESPACE, /[ \t]+/, skip: true
    end.compile
  end

  describe "LKT1" do
    describe ".encode and .decode" do
      it "encodes and decodes a program" do
        lkt1_instance = LexerKit::Format::LKT1.new(simple_program)
        json_string = lkt1_instance.encode
        expect(json_string).to be_a(String)
        expect(json_string).to include('"format":"lkt1"')
        expect(json_string).to include('"codec":"deflate+base64"')

        decoded_instance = LexerKit::Format::LKT1.decode(json_string)
        expect(decoded_instance).to be_a(LexerKit::Format::LKT1)
        expect(decoded_instance.program).to be_a(LexerKit::IR::CompiledProgram)
        expect(decoded_instance.program.tokens).to eq(simple_program.tokens)
      end

      it "uses deflate+base64 codec" do
        json_string = LexerKit::Format::LKT1.new(simple_program).encode
        container = JSON.parse(json_string)
        expect(container["codec"]).to eq("deflate+base64")
      end

      it "includes SHA256 hash" do
        json_string = LexerKit::Format::LKT1.new(simple_program).encode
        container = JSON.parse(json_string)
        expect(container["sha256"]).to be_a(String)
        expect(container["sha256"].length).to eq(64) # SHA256 hex length
      end

      it "includes uncompressed length" do
        json_string = LexerKit::Format::LKT1.new(simple_program).encode
        container = JSON.parse(json_string)
        expect(container["uncompressed_len"]).to be_a(Integer)
        expect(container["uncompressed_len"]).to be > 0
      end

      it "rejects unknown codec" do
        json_string = LexerKit::Format::LKT1.new(simple_program).encode
        container = JSON.parse(json_string)
        container["codec"] = "unknown"

        expect do
          LexerKit::Format::LKT1.decode(JSON.generate(container))
        end.to raise_error(LexerKit::IntegrityError, /Unknown codec/)
      end

      it "rejects SHA256 mismatch" do
        json_string = LexerKit::Format::LKT1.new(simple_program).encode
        container = JSON.parse(json_string)
        container["sha256"] = "0" * 64

        expect do
          LexerKit::Format::LKT1.decode(JSON.generate(container))
        end.to raise_error(LexerKit::IntegrityError, /SHA256 mismatch/)
      end

      it "rejects unknown format" do
        json_string = LexerKit::Format::LKT1.new(simple_program).encode
        container = JSON.parse(json_string)
        container["format"] = "unknown"

        expect do
          LexerKit::Format::LKT1.decode(JSON.generate(container))
        end.to raise_error(LexerKit::IntegrityError, /Unknown format/)
      end
    end

    describe ".load and .save" do
      it "saves and loads a program from file" do
        Tempfile.create(["test", ".lkt1"]) do |f|
          LexerKit::Format::LKT1.new(simple_program).save(f.path)
          expect(File.exist?(f.path)).to be true

          loaded_instance = LexerKit::Format::LKT1.load(f.path)
          expect(loaded_instance).to be_a(LexerKit::Format::LKT1)
          expect(loaded_instance.program).to be_a(LexerKit::IR::CompiledProgram)
          expect(loaded_instance.program.tokens).to eq(simple_program.tokens)
        end
      end
    end
  end

  describe "LKB1" do
    describe ".encode and .decode" do
      it "encodes and decodes a program" do
        lkb1_instance = LexerKit::Format::LKB1.new(simple_program)
        binary = lkb1_instance.encode
        expect(binary).to be_a(String)
        expect(binary.encoding).to eq(Encoding::BINARY)
        expect(binary).to start_with("LKB1")

        decoded_instance = LexerKit::Format::LKB1.decode(binary)
        expect(decoded_instance).to be_a(LexerKit::Format::LKB1)
        expect(decoded_instance.program).to be_a(LexerKit::IR::CompiledProgram)
        expect(decoded_instance.program.tokens).to eq(simple_program.tokens)
      end

      it "includes magic bytes" do
        binary = LexerKit::Format::LKB1.new(simple_program).encode
        expect(binary[0, 4]).to eq("LKB1")
      end

      it "supports metadata" do
        meta = {
          token_count: 10,
          mode_count: 2,
          instruction_count: 100,
          created_at: Time.now.to_i,
          generator_version: "1.0.0"
        }

        lkb1_instance = LexerKit::Format::LKB1.new(simple_program, meta: meta)
        binary = lkb1_instance.encode
        decoder = LexerKit::Format::LKB1::Decoder.new(binary)
        result = decoder.decode_container

        expect(result[:meta][:token_count]).to eq(10)
        expect(result[:meta][:mode_count]).to eq(2)
        expect(result[:meta][:instruction_count]).to eq(100)
        expect(result[:meta][:generator_version]).to eq("1.0.0")
      end

      it "verifies SHA256 hash" do
        binary = LexerKit::Format::LKB1.new(simple_program).encode
        # Corrupt the payload
        corrupted = binary.dup
        corrupted[-1] = (corrupted[-1].ord ^ 0xFF).chr

        expect do
          LexerKit::Format::LKB1.decode(corrupted)
        end.to raise_error(LexerKit::IntegrityError, /sha256 mismatch/)
      end

      it "rejects invalid magic" do
        binary = LexerKit::Format::LKB1.new(simple_program).encode
        corrupted = "XXXX#{binary[4..]}"

        expect { LexerKit::Format::LKB1.decode(corrupted) }.to raise_error(LexerKit::IntegrityError, /invalid magic/)
      end

      it "rejects truncated data" do
        binary = LexerKit::Format::LKB1.new(simple_program).encode
        truncated = binary[0, 100]

        expect {  LexerKit::Format::LKB1.decode(truncated) }.to raise_error(LexerKit::IntegrityError, /truncated payload/)
      end
    end

    describe ".load and .save" do
      it "saves and loads a program from file" do
        Tempfile.create(["test", ".lkb1"]) do |f|
          LexerKit::Format::LKB1.new(simple_program).save(f.path)
          expect(File.exist?(f.path)).to be true

          loaded_instance = LexerKit::Format::LKB1.load(f.path)
          expect(loaded_instance).to be_a(LexerKit::Format::LKB1)
          expect(loaded_instance.program).to be_a(LexerKit::IR::CompiledProgram)
          expect(loaded_instance.program.tokens).to eq(simple_program.tokens)
        end
      end

      it "saves with metadata" do
        meta = {
          token_count: 5,
          generator_version: "test"
        }

        Tempfile.create(["test", ".lkb1"]) do |f|
          LexerKit::Format::LKB1.new(simple_program, meta: meta).save(f.path)

          binary = File.binread(f.path)
          decoder = LexerKit::Format::LKB1::Decoder.new(binary)
          result = decoder.decode_container
          expect(result[:meta][:token_count]).to eq(5)
          expect(result[:meta][:generator_version]).to eq("test")
        end
      end
    end
  end

  describe "Format interoperability" do
    it "can convert between LKT1 and LKB1" do
      # LKT1 -> LKB1
      lkt1_instance = LexerKit::Format::LKT1.new(simple_program)
      lkt1_string = lkt1_instance.encode
      program_from_lkt1 = LexerKit::Format::LKT1.decode(lkt1_string).program
      lkb1_instance = LexerKit::Format::LKB1.new(program_from_lkt1)
      lkb1_binary = lkb1_instance.encode

      # LKB1 -> LKT1
      program_from_lkb1 = LexerKit::Format::LKB1.decode(lkb1_binary).program
      lkt1_instance2 = LexerKit::Format::LKT1.new(program_from_lkb1)
      lkt1_string2 = lkt1_instance2.encode

      # Verify round-trip
      final_program = LexerKit::Format::LKT1.decode(lkt1_string2).program
      expect(final_program.tokens).to eq(simple_program.tokens)
    end
  end

  describe "Format validation" do
    describe "LKT1 exception handling" do
      it "wraps JSON parse errors" do
        expect do
          LexerKit::Format::LKT1.decode("invalid json")
        end.to raise_error(LexerKit::IntegrityError, /Invalid JSON/)
      end

      it "wraps Base64 decode errors" do
        json = '{"format":"lkt1","codec":"deflate+base64","kind":"program","data":"invalid!!!base64"}'
        expect do
          LexerKit::Format::LKT1.decode(json)
        end.to raise_error(LexerKit::IntegrityError, /Decoding error/)
      end

      it "wraps Zlib decompression errors" do
        json = "{\"format\":\"lkt1\",\"codec\":\"deflate+base64\",\"kind\":\"program\",\"data\":\"YWJjZA==\",\"sha256\":\"#{'0' * 64}\"}"
        expect do
          LexerKit::Format::LKT1.decode(json)
        end.to raise_error(LexerKit::IntegrityError) # Either decompression or SHA256 mismatch
      end
    end

    describe "LKB1 TLV validation" do
      it "rejects TLV string exceeding 65535 bytes" do
        long_string = "a" * 65536
        expect do
          LexerKit::Format::LKB1.new(simple_program, meta: { build_id: long_string }).encode
        end.to raise_error(ArgumentError, /TLV string length exceeds maximum/)
      end

      it "rejects u16 value out of range" do
        expect do
          LexerKit::Format::LKB1.new(simple_program, meta: { mode_count: 65536 }).encode
        end.to raise_error(ArgumentError, /TLV u16 value out of range/)
      end

      it "rejects u32 value out of range" do
        expect do
          LexerKit::Format::LKB1.new(simple_program, meta: { token_count: 4294967296 }).encode
        end.to raise_error(ArgumentError, /TLV u32 value out of range/)
      end

      it "rejects negative values" do
        expect do
          LexerKit::Format::LKB1.new(simple_program, meta: { token_count: -1 }).encode
        end.to raise_error(ArgumentError, /TLV u32 value out of range/)
      end

      it "rejects non-UTF-8 strings" do
        invalid_utf8 = "\xFF\xFE".dup.force_encoding(Encoding::BINARY)
        expect do
          LexerKit::Format::LKB1.new(simple_program, meta: { build_id: invalid_utf8 }).encode
        end.to raise_error(ArgumentError, /TLV string must be valid UTF-8/)
      end
    end

    describe "LKB1 flags validation" do
      it "rejects compressed payload flag" do
        binary = LexerKit::Format::LKB1.new(simple_program).encode
        # Set FLAG_PAYLOAD_COMPRESSED (bit 0)
        corrupted = binary.dup
        flags_pos = 6 # After magic (4) and header_version (2)
        flags = corrupted.byteslice(flags_pos, 2).unpack1("S>")
        flags |= 1 # FLAG_PAYLOAD_COMPRESSED
        corrupted[flags_pos, 2] = [flags].pack("S>")

        expect do
          LexerKit::Format::LKB1.decode(corrupted)
        end.to raise_error(LexerKit::IntegrityError, /compressed payload is not supported/)
      end

      it "rejects encrypted payload flag" do
        binary = LexerKit::Format::LKB1.new(simple_program).encode
        # Set FLAG_PAYLOAD_ENCRYPTED (bit 1)
        corrupted = binary.dup
        flags_pos = 6
        flags = corrupted.byteslice(flags_pos, 2).unpack1("S>")
        flags |= 2 # FLAG_PAYLOAD_ENCRYPTED
        corrupted[flags_pos, 2] = [flags].pack("S>")

        expect do
          LexerKit::Format::LKB1.decode(corrupted)
        end.to raise_error(LexerKit::IntegrityError, /encrypted payload is not supported/)
      end
    end
  end
end
