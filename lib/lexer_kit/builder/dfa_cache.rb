# frozen_string_literal: true

module LexerKit
  class Builder
    # The DFA of each Regexp pattern, built once and shared by the Validator and the Compiler.
    class DFACache
      def initialize
        @tables = {}
      end

      # @param pattern [Regexp, Object] a Regexp, or a pattern object Regex.parse takes (e.g. utf8_range)
      # @return [IR::DFATable]
      def fetch(pattern)
        @tables[key(pattern)] ||= DFA.compile_regex(DFA::RegexAST::Regex.parse(pattern))
      end

      private

      # A Regexp's options (e.g. /i) change its DFA, so they are part of the key.
      def key(pattern)
        pattern.is_a?(Regexp) ? [pattern.source, pattern.options] : pattern
      end
    end
  end
end
