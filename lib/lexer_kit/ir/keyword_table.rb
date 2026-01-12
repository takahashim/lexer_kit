# frozen_string_literal: true

module LexerKit
  module IR
    # KeywordTable maps keyword strings to token IDs.
    # Used for efficient O(1) keyword lookup after identifier match.
    class KeywordTable
      attr_reader :base_token_id, :keywords

      # @param base_token_id [Integer] identifier token ID (used when not a keyword)
      # @param keywords [Hash{String => Integer}] keyword string → token ID
      def initialize(base_token_id:, keywords:)
        @base_token_id = base_token_id
        @keywords = keywords.freeze
      end

      # Look up a string and return the appropriate token ID
      # @param text [String] the matched string
      # @return [Integer] keyword token ID if found, otherwise base_token_id
      def lookup(text)
        @keywords[text] || @base_token_id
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
      def to_binary
        parts = []

        # Base token ID (u16)
        parts << [@base_token_id].pack("S>")

        # Keyword count (u16)
        parts << [@keywords.size].pack("S>")

        # Keywords
        @keywords.each do |key, token_id|
          key_bytes = key.b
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
      def self.from_binary(bytes)
        pos = 0

        # Base token ID
        base_token_id = bytes.byteslice(pos, 2).unpack1("S>")
        pos += 2

        # Keyword count
        keyword_count = bytes.byteslice(pos, 2).unpack1("S>")
        pos += 2

        # Keywords
        keywords = {}
        keyword_count.times do
          key_len = bytes.byteslice(pos, 2).unpack1("S>")
          pos += 2
          key = bytes.byteslice(pos, key_len).force_encoding(Encoding::UTF_8)
          pos += key_len
          token_id = bytes.byteslice(pos, 2).unpack1("S>")
          pos += 2
          keywords[key] = token_id
        end

        [new(base_token_id: base_token_id, keywords: keywords), pos]
      end
    end
  end
end
