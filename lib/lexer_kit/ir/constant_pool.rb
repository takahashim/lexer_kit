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

      # Encode to binary (entry lengths are u32 since format version 4)
      # @return [String]
      # @raise [ArgumentError] if the count or an entry length does not fit its field
      def to_binary
        parts = []

        # Count (u16)
        parts << [Limits.check!(@entries.size, Limits::U16_MAX, "number of constants")].pack("S>")

        # Entries: [length (u32), bytes...]
        @entries.each do |entry|
          parts << [Limits.check!(entry.bytesize, Limits::U32_MAX, "length of a constant")].pack("L>")
          parts << entry
        end

        parts.join
      end

      # Decode from binary.
      #
      # Entries keep their positions: constant IDs in the instructions refer to them, so
      # duplicates are kept as separate entries (as `add_uninterned` and `replace` make them).
      # @param bytes [String]
      # @return [Array(ConstantPool, Integer)] [pool, bytes_consumed]
      # @raise [ArgumentError] if the data is truncated
      def self.from_binary(bytes)
        pos = 0

        count = read(bytes, pos, 2).unpack1("S>")
        pos += 2

        pool = new
        count.times do
          len = read(bytes, pos, 4).unpack1("L>")
          pos += 4

          pool.append_decoded(read(bytes, pos, len))
          pos += len
        end

        [pool, pos]
      end

      def self.read(bytes, pos, len)
        data = bytes.byteslice(pos, len)
        raise ArgumentError, "constant pool is truncated" if data.nil? || data.bytesize != len

        data
      end
      private_class_method :read

      # Append a decoded entry at the next position (no interning).
      # @api private
      def append_decoded(value)
        value = value.b.freeze
        @index[value] = @entries.size unless @index.key?(value)
        @entries << value
      end

      def inspect
        "#<ConstantPool size=#{@entries.size}>"
      end
    end
  end
end
