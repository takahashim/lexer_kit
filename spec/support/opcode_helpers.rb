# frozen_string_literal: true

module LexerKit
  module TestSupport
    # Helpers for encoding/decoding opcode arguments.
    #
    # Many opcodes pack two values into a single 24-bit argument:
    #   - High 10 bits: first value (max 1023)
    #   - Low 14 bits: second value (max 16383)
    #
    # @example
    #   include LexerKit::TestSupport::OpcodeHelpers
    #   arg = encode_arg(token_id: 42, target: 100)
    #
    module OpcodeHelpers
      # Bit widths for packed arguments
      TARGET_BITS = 14
      TARGET_MASK = (1 << TARGET_BITS) - 1  # 0x3FFF

      # Encode two values into a packed argument.
      #
      # @param high [Integer] value for high 10 bits (token_id, order, const_id, etc.)
      # @param low [Integer] value for low 14 bits (target, action_ip, etc.)
      # @return [Integer] packed argument
      def encode_arg(high:, low:)
        (high << TARGET_BITS) | (low & TARGET_MASK)
      end

      # Decode a packed argument into two values.
      #
      # @param arg [Integer] packed argument
      # @return [Array(Integer, Integer)] [high, low] values
      def decode_arg(arg)
        high = arg >> TARGET_BITS
        low = arg & TARGET_MASK
        [high, low]
      end

      # Convenience aliases for common use cases
      alias encode_token_jump encode_arg
      alias encode_order_action encode_arg
      alias encode_const_target encode_arg
    end
  end
end
