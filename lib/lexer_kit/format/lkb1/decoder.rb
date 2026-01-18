# frozen_string_literal: true

require "digest"

module LexerKit
  module Format
    class LKB1
      # Decoder handles binary deserialization of LKB1 format
      class Decoder
        def initialize(bytes)
          @bytes = bytes
          @pos = 0
        end

        def decode_container
          raise ArgumentError, "too short" if @bytes.bytesize < FIXED_HEADER_LEN

          magic = read_bytes(4)
          raise ArgumentError, "invalid magic: #{magic.inspect}" unless magic == MAGIC

          header_version = read_u16
          raise ArgumentError, "unsupported header version: #{header_version}" unless header_version == HEADER_VERSION

          flags = read_u16

          # Reject unsupported flags
          if (flags & FLAG_PAYLOAD_COMPRESSED) != 0
            raise ArgumentError, "compressed payload is not supported"
          end

          if (flags & FLAG_PAYLOAD_ENCRYPTED) != 0
            raise ArgumentError, "encrypted payload is not supported"
          end

          header_len = read_u32
          raise ArgumentError, "invalid header_len: #{header_len}" if header_len < FIXED_HEADER_LEN

          payload_len = read_u32
          format_version = read_u16

          @pos += 2 # reserved

          sha256 = read_bytes(32)

          meta = {}
          if header_len > @pos
            meta_bytes = @bytes.byteslice(@pos, header_len - @pos)
            meta = decode_tlv(meta_bytes)
            @pos = header_len
          end

          total_len = header_len + payload_len
          raise ArgumentError, "truncated payload" if @bytes.bytesize < total_len

          payload = @bytes.byteslice(header_len, payload_len)

          if (flags & FLAG_PAYLOAD_SHA256) != 0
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

        private

        def read_bytes(length)
          result = @bytes.byteslice(@pos, length)
          @pos += length
          result
        end

        def read_u16
          @bytes.byteslice(@pos, 2).unpack1("S>").tap { @pos += 2 }
        end

        def read_u32
          @bytes.byteslice(@pos, 4).unpack1("L>").tap { @pos += 4 }
        end

        def decode_tlv(bytes)
          pos = 0
          meta = {}
          while pos + 4 <= bytes.bytesize
            type = bytes.byteslice(pos, 2).unpack1("S>")
            pos += 2
            len = bytes.byteslice(pos, 2).unpack1("S>")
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
      end
    end
  end
end
