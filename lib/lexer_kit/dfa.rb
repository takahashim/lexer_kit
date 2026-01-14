# frozen_string_literal: true

require_relative "dfa/regex_ast"
require_relative "dfa/utf8_range"
require_relative "dfa/case_folding"
require_relative "dfa/char_class_collector"
require_relative "dfa/regex_parser"
require_relative "dfa/nfa"
require_relative "dfa/dfa_minimizer"
require_relative "dfa/byte_class_builder"
require_relative "dfa/dfa_builder"

module LexerKit
  # DFA module provides regex to DFA compilation.
  module DFA
    # Compile a single regex pattern to DFA
    # @param pattern [Regexp, String] regex pattern
    # @param token_id [Integer] token ID for accepting state
    # @return [IR::DFATable]
    def self.compile_regex(pattern, token_id = 0)
      ast = if pattern.is_a?(RegexAstProvider)
              pattern.to_regex_ast
            else
              source = pattern.is_a?(Regexp) ? pattern.source : pattern
              case_insensitive = pattern.is_a?(Regexp) && pattern.casefold?
              RegexParser.new(source, case_insensitive: case_insensitive).parse
            end
      nfa = NFA.from_ast(ast, token_id)
      DFABuilder.new(nfa).build
    end

    # Compute the set of possible first bytes for a regex pattern
    # @param pattern [Regexp, String] regex pattern
    # @return [Set<Integer>] set of bytes (0-255)
    def self.first_byte_set(pattern)
      ast = if pattern.is_a?(RegexAstProvider)
              pattern.to_regex_ast
            else
              source = pattern.is_a?(Regexp) ? pattern.source : pattern
              case_insensitive = pattern.is_a?(Regexp) && pattern.casefold?
              RegexParser.new(source, case_insensitive: case_insensitive).parse
            end
      nfa = NFA.from_ast(ast)
      nfa.first_byte_set
    end
  end
end
