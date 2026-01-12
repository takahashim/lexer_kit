# frozen_string_literal: true

module LexerKit
  module DFA
    class Utf8RangePattern
      include LexerKit::RegexAstProvider

      def initialize(ranges)
        @ranges = ranges
      end

      def to_regex_ast
        Utf8Range.ast_for_ranges(@ranges)
      end
    end
  end
end
