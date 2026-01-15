# frozen_string_literal: true

module LexerKit
  module IR
    # KeywordTable maps keyword strings to token IDs.
    # Used for efficient O(1) keyword lookup after identifier match.
    #
    # Keywords must be UTF-8 encoded strings. This is consistent with
    # LexerKit's token specification which requires UTF-8 encoding.
    class KeywordTable
      attr_reader :base_token_id, :keywords

      # @param base_token_id [Integer] identifier token ID (used when not a keyword)
      # @param keywords [Hash{String => Integer}] UTF-8 keyword string → token ID
      def initialize(base_token_id:, keywords:)
        validate_base_token_id(base_token_id)
        validate_keywords(keywords)

        @base_token_id = base_token_id
        @keywords = keywords.freeze
      end

      # Encode to binary format
      # Format:
      #   base_token_id: u16
      #   keyword_count: u16
      #   for each keyword:
      #     key_len: u16
      #     key: bytes
      #     token_id: u16
      # @return [String]
      # @raise [ArgumentError] if keyword count or any keyword length exceeds u16 limit
      def to_binary
        # Validate keyword count fits in u16
        if @keywords.size > 0xFFFF
          raise ArgumentError, "Too many keywords (#{@keywords.size}): maximum is 65535"
        end

        parts = []

        # Base token ID (u16)
        parts << [@base_token_id].pack("S>")

        # Keyword count (u16)
        parts << [@keywords.size].pack("S>")

        # Keywords
        @keywords.each do |key, token_id|
          key_bytes = key.b

          # Validate keyword length fits in u16
          if key_bytes.bytesize > 0xFFFF
            raise ArgumentError, "Keyword too long (#{key_bytes.bytesize} bytes): maximum is 65535 bytes"
          end

          parts << [key_bytes.bytesize].pack("S>")
          parts << key_bytes
          parts << [token_id].pack("S>")
        end

        parts.join
      end

      # Convert to format suitable for C native loading
      # @return [Hash] data for C extension
      def to_native_format
        {
          base_token_id: @base_token_id,
          keywords: @keywords.map { |key, token_id| [key.b, token_id] }
        }
      end

      # Decode from binary
      # @param bytes [String]
      # @return [Array(KeywordTable, Integer)] table and consumed bytes
      # @raise [LexerKit::InvalidBinaryError] if binary data is invalid
      def self.from_binary(bytes)
        raise LexerKit::InvalidBinaryError, "Binary data too short (expected at least 4 bytes, got #{bytes.bytesize})" if bytes.bytesize < 4

        pos = 0

        # Base token ID
        base_token_id = bytes.byteslice(pos, 2)&.unpack1("S>")
        raise LexerKit::InvalidBinaryError, "Invalid header data" if base_token_id.nil?
        pos += 2

        # Keyword count
        keyword_count = bytes.byteslice(pos, 2)&.unpack1("S>")
        raise LexerKit::InvalidBinaryError, "Invalid header data" if keyword_count.nil?
        pos += 2

        # Keywords
        keywords = {}
        keyword_count.times do
          raise LexerKit::InvalidBinaryError, "Unexpected end of data while reading keyword entry" if pos + 2 > bytes.bytesize

          key_len = bytes.byteslice(pos, 2)&.unpack1("S>")
          raise LexerKit::InvalidBinaryError, "Invalid key length" if key_len.nil?
          pos += 2

          raise LexerKit::InvalidBinaryError, "Unexpected end of data while reading keyword" if pos + key_len + 2 > bytes.bytesize

          key = bytes.byteslice(pos, key_len).force_encoding(Encoding::UTF_8)
          pos += key_len

          token_id = bytes.byteslice(pos, 2)&.unpack1("S>")
          raise LexerKit::InvalidBinaryError, "Invalid token ID" if token_id.nil?
          pos += 2

          keywords[key] = token_id
        end

        [new(base_token_id: base_token_id, keywords: keywords), pos]
      rescue LexerKit::InvalidBinaryError
        raise
      rescue => e
        raise LexerKit::InvalidBinaryError, "Failed to parse binary data: #{e.message}"
      end

      private

      def validate_base_token_id(id)
        unless id.is_a?(Integer) && id >= 0 && id <= 0xFFFF
          raise ArgumentError, "base_token_id must be a 16-bit unsigned integer (0..65535), got: #{id.inspect}"
        end
      end

      def validate_keywords(keywords)
        unless keywords.is_a?(Hash)
          raise ArgumentError, "keywords must be a Hash, got: #{keywords.class}"
        end

        keywords.each do |keyword, token_id|
          validate_keyword(keyword)
          validate_token_id(token_id)
        end
      end

      def validate_keyword(keyword)
        unless keyword.is_a?(String)
          raise ArgumentError, "keyword must be a String, got: #{keyword.inspect}"
        end

        if keyword.empty?
          raise ArgumentError, "keyword must not be empty"
        end

        unless keyword.encoding == Encoding::UTF_8 || keyword.encoding == Encoding::US_ASCII
          raise ArgumentError, "keyword must be UTF-8 encoded, got: #{keyword.encoding}"
        end

        unless keyword.valid_encoding?
          raise ArgumentError, "keyword contains invalid UTF-8 byte sequence"
        end
      end

      def validate_token_id(token_id)
        unless token_id.is_a?(Integer) && token_id >= 0 && token_id <= 0xFFFF
          raise ArgumentError, "token_id must be a 16-bit unsigned integer (0..65535), got: #{token_id.inspect}"
        end
      end
    end
  end
end
