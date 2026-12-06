# frozen_string_literal: true

require "digest"
require_relative "lkb1/decoder"

module LexerKit
  module Format
    # LKB1 (LexerKit Binary format version 1) is a binary container format
    # for compiled lexer programs. It provides efficient loading with optional
    # metadata and integrity checking via SHA256.
    class LKB1
      MAGIC = "LKB1"
      HEADER_VERSION = 4
      FIXED_HEADER_LEN = 52

      FLAG_PAYLOAD_COMPRESSED = 1 << 0
      FLAG_PAYLOAD_ENCRYPTED = 1 << 1
      FLAG_PAYLOAD_SHA256 = 1 << 2
      FLAG_META = 1 << 3

      TLV_BUILD_ID = 0x0001
      TLV_SOURCE_VERSION = 0x0002
      TLV_TOKEN_COUNT = 0x0003
      TLV_MODE_COUNT = 0x0004
      TLV_INSTRUCTION_COUNT = 0x0005
      TLV_CREATED_AT = 0x0006
      TLV_GENERATOR_VERSION = 0x0007

      # TLV length is u16, so string data cannot exceed this
      TLV_MAX_STRING_LENGTH = (2**16) - 1 # 65535 bytes

      attr_reader :program, :meta

      # Create a new LKB1 instance from a compiled program
      # @param program [IR::CompiledProgram] compiled lexer program
      # @param meta [Hash] optional metadata
      def initialize(program, meta: {})
        @program = program
        @meta = meta
      end

      # Load a compiled lexer program from a .lkb1 file
      # @param path [String] path to .lkb1 file
      # @return [LKB1] LKB1 instance
      def self.load(path)
        bytes = File.binread(path)
        decode(bytes)
      end

      # Save a compiled lexer program to a .lkb1 file (shortcut)
      # @param program [IR::CompiledProgram] compiled lexer program
      # @param path [String] output file path
      # @param meta [Hash] optional metadata for header
      def self.save(program, path:, meta: {})
        new(program, meta: meta).save(path)
      end

      # Decode a compiled lexer program from lkb1 binary data
      # @param bytes [String] binary data
      # @return [LKB1] LKB1 instance
      def self.decode(bytes)
        decoded = Decoder.new(bytes).decode_container
        header = decoded[:header]

        unless IR::Serializer::READABLE_FORMAT_VERSIONS.include?(header[:format_version])
          raise LexerKit::IntegrityError, "Unsupported format version: #{header[:format_version]}"
        end

        # from_binary loads the native program too
        program = IR::CompiledProgram.from_binary(decoded[:payload])
        new(program, meta: decoded[:meta])
      rescue ArgumentError, LexerKit::InvalidBinaryError => e
        raise LexerKit::IntegrityError, e.message
      end

      # Encode the program to lkb1 binary data
      # @return [String] binary data
      def encode
        payload = @program.to_binary

        # Auto-generate metadata from program
        default_meta = {
          token_count: @program.token_names.size,
          mode_count: @program.mode_names.size,
          instruction_count: @program.instructions.size,
          created_at: Time.now.to_i,
          generator_version: LexerKit::VERSION
        }

        encode_container(
          payload,
          meta: default_meta.merge(@meta),
          format_version: IR::Serializer::FORMAT_VERSION
        )
      end

      # Save the program to a .lkb1 file
      # @param path [String] output file path
      def save(path)
        File.binwrite(path, encode)
      end

      private

      # Encode binary container with metadata
      # @param payload [String] binary payload
      # @param format_version [Integer] format version number
      # @param meta [Hash] metadata
      # @return [String] binary container
      def encode_container(payload, format_version:, meta: {})
        flags = FLAG_PAYLOAD_SHA256
        tlv = encode_tlv(meta)
        flags |= FLAG_META unless tlv.empty?

        sha256 = Digest::SHA256.digest(payload)
        header_len = FIXED_HEADER_LEN + tlv.bytesize

        header = []
        header << MAGIC
        header << [HEADER_VERSION].pack("S>")
        header << [flags].pack("S>")
        header << [header_len].pack("L>")
        header << [payload.bytesize].pack("L>")
        header << [format_version].pack("S>")
        header << [0].pack("S>")
        header << sha256
        header << tlv

        header.join + payload
      end

      # Encode metadata as TLV (Type-Length-Value) format
      # @param meta [Hash] metadata
      # @return [String] TLV-encoded binary data
      def encode_tlv(meta)
        parts = []
        add_tlv_string(parts, TLV_BUILD_ID, meta[:build_id])
        add_tlv_string(parts, TLV_SOURCE_VERSION, meta[:source_version])
        add_tlv_u32(parts, TLV_TOKEN_COUNT, meta[:token_count])
        add_tlv_u16(parts, TLV_MODE_COUNT, meta[:mode_count])
        add_tlv_u32(parts, TLV_INSTRUCTION_COUNT, meta[:instruction_count])
        add_tlv_u64(parts, TLV_CREATED_AT, meta[:created_at])
        add_tlv_string(parts, TLV_GENERATOR_VERSION, meta[:generator_version])
        parts.join
      end

      def add_tlv_string(parts, type, value)
        return if value.nil?

        # Ensure UTF-8 encoding and validate
        str = value.to_s
        unless str.encoding == Encoding::UTF_8 || str.force_encoding(Encoding::UTF_8).valid_encoding?
          raise ArgumentError, "TLV string must be valid UTF-8"
        end

        bytes = str.b
        if bytes.bytesize > TLV_MAX_STRING_LENGTH
          raise ArgumentError, "TLV string length exceeds maximum (#{TLV_MAX_STRING_LENGTH} bytes): #{bytes.bytesize}"
        end

        parts << [type, bytes.bytesize].pack("S>S>")
        parts << bytes
      end

      def add_tlv_u16(parts, type, value)
        return if value.nil?

        unless value.is_a?(Integer) && value >= 0 && value <= (2**16) - 1
          raise ArgumentError, "TLV u16 value out of range (0..#{(2**16) - 1}): #{value}"
        end

        parts << [type, 2].pack("S>S>")
        parts << [value].pack("S>")
      end

      def add_tlv_u32(parts, type, value)
        return if value.nil?

        unless value.is_a?(Integer) && value >= 0 && value <= (2**32) - 1
          raise ArgumentError, "TLV u32 value out of range (0..#{(2**32) - 1}): #{value}"
        end

        parts << [type, 4].pack("S>S>")
        parts << [value].pack("L>")
      end

      def add_tlv_u64(parts, type, value)
        return if value.nil?

        unless value.is_a?(Integer) && value >= 0 && value <= (2**64) - 1
          raise ArgumentError, "TLV u64 value out of range (0..#{(2**64) - 1}): #{value}"
        end

        parts << [type, 8].pack("S>S>")
        parts << [value].pack("Q>")
      end
    end
  end
end
