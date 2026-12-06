# frozen_string_literal: true

require "json"
require "zlib"
require "base64"
require "digest"

module LexerKit
  module Format
    # LKT1 (LexerKit Text format version 1) is a JSON-based container format
    # for compiled lexer programs. It supports compression and includes
    # integrity checking via SHA256.
    class LKT1
      attr_reader :program

      # Create a new LKT1 instance from a compiled program
      # @param program [IR::CompiledProgram] compiled lexer program
      def initialize(program)
        @program = program
      end

      # Load a compiled lexer program from a .lkt1 file
      # @param path [String] path to .lkt1 file
      # @return [LKT1] LKT1 instance
      def self.load(path)
        content = File.read(path)
        decode(content)
      end

      # Save a compiled lexer program to a .lkt1 file (shortcut)
      # @param program [IR::CompiledProgram] compiled lexer program
      # @param path [String] output file path
      def self.save(program, path:)
        new(program).save(path)
      end

      # Decode a compiled lexer program from lkt1 JSON string
      # @param json_string [String] lkt1 JSON string
      # @return [LKT1] LKT1 instance
      def self.decode(json_string)
        container = JSON.parse(json_string, symbolize_names: true)

        # Validate format
        unless container[:format] == "lkt1"
          raise LexerKit::IntegrityError, "Unknown format: #{container[:format]}"
        end

        unless container[:kind] == "program"
          raise LexerKit::IntegrityError, "Unknown kind: #{container[:kind]}"
        end

        # Decode based on codec
        unless container[:codec] == "deflate+base64"
          raise LexerKit::IntegrityError, "Unknown codec: #{container[:codec]}"
        end

        compressed = Base64.strict_decode64(container[:data])
        binary = Zlib::Inflate.inflate(compressed)

        # Verify integrity (sha256 is required)
        unless container[:sha256]
          raise LexerKit::IntegrityError, "Missing required field: sha256"
        end

        actual_hash = Digest::SHA256.hexdigest(binary)
        unless actual_hash == container[:sha256]
          raise LexerKit::IntegrityError, "SHA256 mismatch: expected #{container[:sha256]}, got #{actual_hash}"
        end

        if container[:uncompressed_len] && binary.bytesize != container[:uncompressed_len]
          raise LexerKit::IntegrityError, "Length mismatch: expected #{container[:uncompressed_len]}, got #{binary.bytesize}"
        end

        # from_binary loads the native program too
        program = IR::CompiledProgram.from_binary(binary)
        new(program)
      rescue JSON::ParserError => e
        raise LexerKit::IntegrityError, "Invalid JSON: #{e.message}"
      rescue LexerKit::InvalidBinaryError => e
        raise LexerKit::IntegrityError, e.message
      rescue ArgumentError => e
        # Base64 decode errors
        raise LexerKit::IntegrityError, "Decoding error: #{e.message}"
      rescue Zlib::Error => e
        raise LexerKit::IntegrityError, "Decompression error: #{e.message}"
      end

      # Encode the program to lkt1 JSON string
      # @return [String] JSON string
      def encode
        binary = @program.to_binary
        compressed = Zlib::Deflate.deflate(binary)
        encoded = Base64.strict_encode64(compressed)

        JSON.generate({
          format: "lkt1",
          codec: "deflate+base64",
          kind: "program",
          table_version: 2,
          uncompressed_len: binary.bytesize,
          sha256: Digest::SHA256.hexdigest(binary),
          data: encoded
        })
      end

      # Save the program to a .lkt1 file
      # @param path [String] output file path
      def save(path)
        File.write(path, encode)
      end
    end
  end
end
