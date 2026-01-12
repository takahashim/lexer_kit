# frozen_string_literal: true

module LexerKit
  module IR
    # JumpTable for SWITCH_BYTE instruction.
    # Maps bytes to instruction offsets.
    class JumpTable
      attr_reader :entries, :default_offset

      # @param entries [Hash<Integer, Integer>] byte → offset mapping
      # @param default_offset [Integer] offset for unmatched bytes
      def initialize(entries:, default_offset:)
        @entries = entries.freeze
        @default_offset = default_offset
      end

      # Get offset for a byte
      # @param byte [Integer]
      # @return [Integer] instruction offset
      def lookup(byte)
        @entries[byte] || @default_offset
      end

      # Encode to binary
      # @return [String]
      def to_binary
        parts = []

        # Default offset (u24)
        parts << [
          (@default_offset >> 16) & 0xFF,
          (@default_offset >> 8) & 0xFF,
          @default_offset & 0xFF
        ].pack("C3")

        # Entry count (u16)
        parts << [@entries.size].pack("S>")

        # Entries: [byte (u8), offset (u24)] pairs
        @entries.each do |byte, offset|
          parts << [
            byte,
            (offset >> 16) & 0xFF,
            (offset >> 8) & 0xFF,
            offset & 0xFF
          ].pack("C4")
        end

        parts.join
      end

      # Decode from binary
      # @param bytes [String]
      # @return [Array(JumpTable, Integer)] [table, bytes_consumed]
      def self.from_binary(bytes)
        pos = 0

        d1, d2, d3 = bytes.byteslice(pos, 3).unpack("C3")
        default_offset = (d1 << 16) | (d2 << 8) | d3
        pos += 3

        entry_count = bytes.byteslice(pos, 2).unpack1("S>")
        pos += 2

        entries = {}
        entry_count.times do
          byte, o1, o2, o3 = bytes.byteslice(pos, 4).unpack("C4")
          offset = (o1 << 16) | (o2 << 8) | o3
          entries[byte] = offset
          pos += 4
        end

        [new(entries: entries, default_offset: default_offset), pos]
      end

      def inspect
        "#<JumpTable entries=#{@entries.size} default=#{@default_offset}>"
      end

      # Convert to format suitable for C native loading
      # Returns dense 256-entry lookup table for O(1) access
      # @return [Hash] data for C extension
      def to_native_format
        # Build dense lookup table: all 256 bytes → offset
        lookup = Array.new(256, @default_offset)
        @entries.each { |byte, offset| lookup[byte] = offset }
        {
          lookup: lookup.pack("L>*"), # 256 * 4 = 1024 bytes
          default_offset: @default_offset # For EOF case
        }
      end
    end
  end
end
