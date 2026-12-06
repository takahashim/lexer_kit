# frozen_string_literal: true

module LexerKit
  module IR
    # Widths of the fields of the program binary (docs/ir-spec.md §5).
    #
    # `pack` truncates a value that does not fit its field instead of raising, so every
    # encoder checks its values here first. A value that does not fit is an error, never
    # a silently different program.
    module Limits
      U8_MAX = 0xFF
      U16_MAX = 0xFFFF
      U24_MAX = 0xFF_FFFF
      U32_MAX = 0xFFFF_FFFF

      # Packed instruction arguments: (upper << 14) | lower (docs/ir-spec.md §3).
      PACKED_UPPER_MAX = 0x3FF  # 10 bits
      PACKED_LOWER_MAX = 0x3FFF # 14 bits
      PACKED_LOWER_BITS = 14

      module_function

      # @param value [Integer]
      # @param max [Integer]
      # @param what [String] what the value is, for the error message
      # @return [Integer] value
      # @raise [ArgumentError] if value is not an integer in 0..max
      def check!(value, max, what)
        return value if value.is_a?(Integer) && value >= 0 && value <= max

        raise ArgumentError, "#{what} (#{value.inspect}) does not fit in the program binary: the maximum is #{max}"
      end

      # UTF-8 bytes of a string whose length is written as u16.
      # @return [String] binary string
      # @raise [ArgumentError] if the string is too long or cannot be converted to UTF-8
      def u16_string!(string, what)
        bytes = begin
          string.to_s.encode(Encoding::UTF_8).b
        rescue EncodingError => e
          raise ArgumentError, "#{what} (#{string.inspect}) cannot be written as UTF-8: #{e.message}"
        end
        check!(bytes.bytesize, U16_MAX, "length of #{what}")
        bytes
      end
    end
  end
end
