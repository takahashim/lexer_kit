# frozen_string_literal: true

require "digest"

module LexerKit
  module BinaryContainer
    class LKB1
      MAGIC = "LKB1"
      HEADER_VERSION = 4
      FIXED_HEADER_LEN = 52

      FLAG_PAYLOAD_COMPRESSED = 1 << 0
      FLAG_PAYLOAD_ENCRYPTED = 1 << 1
      FLAG_SHA256 = 1 << 2
      FLAG_META = 1 << 3

      TLV_BUILD_ID = 0x0001
      TLV_SOURCE_VERSION = 0x0002
      TLV_TOKEN_COUNT = 0x0003
      TLV_MODE_COUNT = 0x0004
      TLV_INSTRUCTION_COUNT = 0x0005
      TLV_CREATED_AT = 0x0006
      TLV_GENERATOR_VERSION = 0x0007

      def self.encode(payload, format_version:, meta: {})
        flags = FLAG_SHA256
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

      def self.decode(bytes)
        raise ArgumentError, "too short" if bytes.bytesize < FIXED_HEADER_LEN

        pos = 0
        magic = bytes.byteslice(pos, 4)
        raise ArgumentError, "invalid magic: #{magic.inspect}" unless magic == MAGIC

        pos += 4

        header_version = read_u16(bytes, pos)
        raise ArgumentError, "unsupported header version: #{header_version}" unless header_version == HEADER_VERSION

        pos += 2

        flags = read_u16(bytes, pos)
        pos += 2

        header_len = read_u32(bytes, pos)
        pos += 4
        raise ArgumentError, "invalid header_len: #{header_len}" if header_len < FIXED_HEADER_LEN

        payload_len = read_u32(bytes, pos)
        pos += 4

        format_version = read_u16(bytes, pos)
        pos += 2

        pos += 2 # reserved

        sha256 = bytes.byteslice(pos, 32)
        pos += 32

        meta = {}
        if header_len > pos
          meta_bytes = bytes.byteslice(pos, header_len - pos)
          meta = decode_tlv(meta_bytes)
          pos = header_len # rubocop:disable Lint/UselessAssignment
        end

        total_len = header_len + payload_len
        raise ArgumentError, "truncated payload" if bytes.bytesize < total_len

        payload = bytes.byteslice(header_len, payload_len)

        if (flags & FLAG_SHA256) != 0
          actual = Digest::SHA256.digest(payload)
          raise ArgumentError, "sha256 mismatch" unless actual == sha256
        end

        {
          payload: payload,
          meta: meta,
          header: {
            header_version: header_version,
            flags: flags,
            header_len: header_len,
            payload_len: payload_len,
            format_version: format_version,
            sha256: sha256
          }
        }
      end

      def self.encode_tlv(meta)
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

      def self.decode_tlv(bytes)
        pos = 0
        meta = {}
        while pos + 4 <= bytes.bytesize
          type = read_u16(bytes, pos)
          pos += 2
          len = read_u16(bytes, pos)
          pos += 2
          raise ArgumentError, "invalid tlv length" if pos + len > bytes.bytesize

          value = bytes.byteslice(pos, len)
          pos += len
          case type
          when TLV_BUILD_ID
            meta[:build_id] = value.force_encoding(Encoding::UTF_8)
          when TLV_SOURCE_VERSION
            meta[:source_version] = value.force_encoding(Encoding::UTF_8)
          when TLV_TOKEN_COUNT
            meta[:token_count] = value.unpack1("L>")
          when TLV_MODE_COUNT
            meta[:mode_count] = value.unpack1("S>")
          when TLV_INSTRUCTION_COUNT
            meta[:instruction_count] = value.unpack1("L>")
          when TLV_CREATED_AT
            meta[:created_at] = value.unpack1("Q>")
          when TLV_GENERATOR_VERSION
            meta[:generator_version] = value.force_encoding(Encoding::UTF_8)
          end
        end
        meta
      end

      def self.add_tlv_string(parts, type, value)
        return if value.nil?

        bytes = value.to_s.b
        parts << [type, bytes.bytesize].pack("S>S>")
        parts << bytes
      end

      def self.add_tlv_u16(parts, type, value)
        return if value.nil?

        parts << [type, 2].pack("S>S>")
        parts << [value].pack("S>")
      end

      def self.add_tlv_u32(parts, type, value)
        return if value.nil?

        parts << [type, 4].pack("S>S>")
        parts << [value].pack("L>")
      end

      def self.add_tlv_u64(parts, type, value)
        return if value.nil?

        parts << [type, 8].pack("S>S>")
        parts << [value].pack("Q>")
      end

      def self.read_u16(bytes, pos)
        bytes.byteslice(pos, 2).unpack1("S>")
      end

      def self.read_u32(bytes, pos)
        bytes.byteslice(pos, 4).unpack1("L>")
      end

      private_class_method :encode_tlv, :decode_tlv,
                           :add_tlv_string, :add_tlv_u16, :add_tlv_u32, :add_tlv_u64,
                           :read_u16, :read_u32
    end
  end
end
