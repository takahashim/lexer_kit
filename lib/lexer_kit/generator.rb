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
  end
end
