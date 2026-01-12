# frozen_string_literal: true

module LexerKit
  module IR
    # ConstantPool stores string constants (delimiters, keywords, etc.)
    class ConstantPool
      attr_reader :entries

      def initialize
        @entries = []
        @index = {}
      end

      # Add a constant and return its ID
      # @param value [String] constant value
      # @return [Integer] constant ID
      def add(value)
        value = value.b.freeze
        return @index[value] if @index.key?(value)

        id = @entries.size
        @entries << value
        @index[value] = id
        id
      end

      # Add a constant without interning
      # @param value [String] constant value
      # @return [Integer] constant ID
      def add_uninterned(value)
        value = value.b.freeze
        id = @entries.size
        @entries << value
        id
      end

      # Replace an existing constant by ID
      # @param id [Integer] constant ID
      # @param value [String] new value
      def replace(id, value)
        value = value.b.freeze
        old = @entries[id]
        @entries[id] = value
        if old && @index[old] == id
          @index.delete(old)
        end
        @index[value] = id unless @index.key?(value)
      end

      # Get constant by ID
      # @param id [Integer]
      # @return [String]
      def get(id)
        @entries[id]
      end

      # Number of constants
      # @return [Integer]
      def size
        @entries.size
      end

      # Encode to binary
      # @return [String]
      def to_binary
        parts = []

        # Count (u16)
        parts << [@entries.size].pack("S>")

        # Entries: [length (u16), bytes...]
        @entries.each do |entry|
          parts << [entry.bytesize].pack("S>")
          parts << entry
        end

        parts.join
      end

      # Decode from binary
      # @param bytes [String]
      # @return [Array(ConstantPool, Integer)] [pool, bytes_consumed]
      def self.from_binary(bytes)
        pos = 0

        count = bytes.byteslice(pos, 2).unpack1("S>")
        pos += 2

        pool = new
        count.times do
          len = bytes.byteslice(pos, 2).unpack1("S>")
          pos += 2

          value = bytes.byteslice(pos, len)
          pool.add(value)
          pos += len
        end

        [pool, pos]
      end

      def inspect
        "#<ConstantPool size=#{@entries.size}>"
      end
    end
  end
end
