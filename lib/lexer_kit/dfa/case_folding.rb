# frozen_string_literal: true

module LexerKit
  module DFA
    # Case folding helpers for ASCII letters.
    # Include this module and set @case_insensitive to use.
    module CaseFolding
      private

      def ascii_letter?(byte)
        byte.between?(0x41, 0x5A) || byte.between?(0x61, 0x7A)
      end

      def case_fold_byte(byte)
        return [byte] unless @case_insensitive && ascii_letter?(byte)

        if byte.between?(0x41, 0x5A) # A-Z
          [byte, byte + 32]
        else # a-z
          [byte - 32, byte]
        end
      end

      def case_fold_range(from, to)
        return [[from, to]] unless @case_insensitive

        ranges = [[from, to]]

        if from <= 0x5A && to >= 0x41
          upper_start = [from, 0x41].max
          upper_end = [to, 0x5A].min
          ranges << [upper_start + 32, upper_end + 32]
        end

        if from <= 0x7A && to >= 0x61
          lower_start = [from, 0x61].max
          lower_end = [to, 0x7A].min
          ranges << [lower_start - 32, lower_end - 32]
        end

        ranges.uniq
      end
    end
  end
end
