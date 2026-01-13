# frozen_string_literal: true

require "json"
require "digest"

module LexerKit
  # Generator creates compiled lexer outputs in various formats.
  class Generator
    FORMAT_VERSION = 2

    # @param compiled [IR::CompiledProgram] compiled lexer program
    def initialize(compiled)
      @compiled = compiled
    end

    # Generate lkt1 JSON container format
    # @return [String] JSON string
    def to_lkt
      require "zlib"
      require "base64"

      binary = @compiled.to_binary
      compressed = Zlib::Deflate.deflate(binary)
      encoded = Base64.strict_encode64(compressed)

      JSON.generate({
        format: "lkt1",
        codec: "deflate+base64",
        kind: "program",
        table_version: FORMAT_VERSION,
        uncompressed_len: binary.bytesize,
        sha256: Digest::SHA256.hexdigest(binary),
        data: encoded
      })
    end

    # Write .lkt file
    # @param path [String] output file path
    def write_lkt(path)
      File.write(path, to_lkt)
    end

    # Generate lkb1 binary container format
    # @param meta [Hash] optional metadata for header
    # @return [String] binary string
    def to_lkb(meta: {})
      payload = @compiled.to_binary
      default_meta = {
        token_count: @compiled.token_names.size,
        mode_count: @compiled.mode_names.size,
        instruction_count: @compiled.instructions.size,
        created_at: Time.now.to_i,
        generator_version: LexerKit::VERSION
      }
      BinaryContainer::LKB1.encode(
        payload,
        meta: default_meta.merge(meta),
        format_version: IR::Serializer::FORMAT_VERSION
      )
    end

    # Write .lkb1 file
    # @param path [String] output file path
    # @param meta [Hash] optional metadata for header
    def write_lkb(path, meta: {})
      File.binwrite(path, to_lkb(meta: meta))
    end
  end
end
