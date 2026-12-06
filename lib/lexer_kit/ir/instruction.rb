# frozen_string_literal: true

module LexerKit
  module IR
    # Instruction represents a single VM instruction.
    # Each instruction has an opcode and an optional argument.
    class Instruction
      attr_reader :opcode, :arg

      # @param opcode [Integer] opcode from Opcode module
      # @param arg [Integer] argument (interpretation depends on opcode)
      def initialize(opcode, arg = 0)
        @opcode = opcode
        @arg = arg
      end

      # Encode to binary (4 bytes: 1 opcode + 3 arg)
      # @return [String] binary representation
      # @raise [ArgumentError] if the opcode or argument does not fit (u8, u24)
      def to_binary
        Limits.check!(@opcode, Limits::U8_MAX, "opcode")
        Limits.check!(@arg, Limits::U24_MAX, "operand of #{Opcode.name(@opcode)}")
        [
          @opcode,
          (@arg >> 16) & 0xFF,
          (@arg >> 8) & 0xFF,
          @arg & 0xFF
        ].pack("C4")
      end

      # Decode from binary
      # @param bytes [String] 4 bytes
      # @return [Instruction]
      def self.from_binary(bytes)
        opcode, a1, a2, a3 = bytes.unpack("C4")
        arg = (a1 << 16) | (a2 << 8) | a3
        new(opcode, arg)
      end

      def to_s
        "#{Opcode.name(@opcode)} #{@arg}"
      end

      def inspect
        "#<Instruction #{self}>"
      end

      def ==(other)
        other.is_a?(Instruction) && @opcode == other.opcode && @arg == other.arg
      end
    end
  end
end
