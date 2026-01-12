# frozen_string_literal: true

require_relative "core/span"
require_relative "core/source"
require_relative "core/diagnostic"
require_relative "core/diagnostic_error"
require_relative "core/token"

module LexerKit
  # Core module provides the foundational types shared by all lexer implementations.
  # These types are designed to be zero-allocation friendly and work with byte offsets.
  module Core
    class IntegrityError < StandardError; end

    # Load a compiled lexer from a .lkt file (lkt1 JSON format)
    # @param path [String] path to .lkt file
    # @return [IR::CompiledProgram] compiled lexer program
    def self.load_lkt(path)
      require "json"
      require "zlib"
      require "base64"
      require "digest"

      content = File.read(path)
      container = JSON.parse(content, symbolize_names: true)

      # Validate format
      unless container[:format] == "lkt1"
        raise IntegrityError, "Unknown format: #{container[:format]}"
      end

      unless container[:kind] == "program"
        raise IntegrityError, "Unknown kind: #{container[:kind]}"
      end

      # Decode based on codec
      unless container[:codec] == "deflate+base64"
        raise IntegrityError, "Unknown codec: #{container[:codec]}"
      end
      compressed = Base64.strict_decode64(container[:data])

      # Decompress
      binary = Zlib::Inflate.inflate(compressed)

      # Verify integrity (sha256 is required)
      unless container[:sha256]
        raise IntegrityError, "Missing required field: sha256"
      end

      actual_hash = Digest::SHA256.hexdigest(binary)
      unless actual_hash == container[:sha256]
        raise IntegrityError, "SHA256 mismatch: expected #{container[:sha256]}, got #{actual_hash}"
      end

      if container[:uncompressed_len] && binary.bytesize != container[:uncompressed_len]
        raise IntegrityError, "Length mismatch: expected #{container[:uncompressed_len]}, got #{binary.bytesize}"
      end

      program = IR::CompiledProgram.from_binary(binary)
      program.load_native! if LexerKit.native?
      program
    end
  end
end
