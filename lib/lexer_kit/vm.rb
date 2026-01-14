# frozen_string_literal: true

module LexerKit
  # VM provides direct access to internal VM operations for testing and debugging.
  #
  # These methods expose the core algorithms used by the C extension's VM,
  # allowing them to be tested independently. Alternative implementations
  # (e.g., Rust) should implement the same behavior.
  #
  # All methods operate on raw byte strings (ASCII-8BIT encoding).
  #
  # NOTE: This module requires the C extension to be loaded.
  # The native_* methods are defined in ext/lexer_kit/lexer_kit_ext.c
  module VM
    class << self
      # Execute a DFA against input and return match length.
      #
      # @param dfa_table [IR::DFATable] compiled DFA table
      # @param input [String] input bytes to match
      # @param start [Integer] starting position in input (default: 0)
      # @return [Integer, nil] matched length, or nil if no match
      #
      # @example
      #   regex = DFA::RegexAST::Regex.parse(/[a-z]+/)
      #   dfa = DFA.compile_regex(regex, 0)
      #   LexerKit::VM.run_dfa(dfa, "hello123") #=> 5
      #   LexerKit::VM.run_dfa(dfa, "123hello") #=> nil
      def run_dfa(dfa_table, input, start: 0)
        native_run_dfa(dfa_table, input, start)
      end

      # Match a literal trie against input.
      #
      # The trie data format is documented in docs/binary_format.md.
      #
      # @param trie_data [String] binary trie data from constant pool
      # @param input [String] input bytes to match
      # @param start [Integer] starting position in input (default: 0)
      # @return [Hash, nil] { length:, order:, action_ip: } or nil if no match
      #
      # @example
      #   result = LexerKit::VM.match_trie(trie_data, "elseif x")
      #   result[:length]    #=> 6
      #   result[:order]     #=> 0
      #   result[:action_ip] #=> 42
      def match_trie(trie_data, input, start: 0)
        native_match_trie(trie_data, input, start)
      end

      # Scan until a delimiter is found.
      #
      # @param input [String] input bytes to scan
      # @param delimiter [String] delimiter to find
      # @param start [Integer] starting position in input (default: 0)
      # @return [Integer, nil] position of delimiter, or nil if not found
      #
      # @example
      #   LexerKit::VM.scan_until("hello\"world", "\"") #=> 5
      #   LexerKit::VM.scan_until("hello world", "\"")  #=> nil
      def scan_until(input, delimiter, start: 0)
        native_scan_until(input, delimiter, start)
      end

      # Scan until delimiter, skipping escape sequences.
      #
      # When both escape and delimiter could match at the same position,
      # the escape takes priority.
      #
      # @param input [String] input bytes to scan
      # @param delimiter [String] delimiter to find
      # @param escape [String] escape sequence to skip
      # @param start [Integer] starting position in input (default: 0)
      # @return [Integer, nil] position of delimiter, or nil if not found
      #
      # @example
      #   LexerKit::VM.scan_until_escape('hello\\"world"', '"', escape: '\\"')
      #   #=> 13 (position of the unescaped quote)
      def scan_until_escape(input, delimiter, escape:, start: 0)
        native_scan_until_escape(input, delimiter, escape, start)
      end

      # Look up a keyword in a keyword table.
      #
      # @param keyword_table [IR::KeywordTable] keyword table to search
      # @param matched_str [String] matched string to look up
      # @return [Integer] token ID (keyword's token ID if found, otherwise base_token_id)
      #
      # @example
      #   table = IR::KeywordTable.new(base_token_id: 1, keywords: { "if" => 10, "else" => 11 })
      #   LexerKit::VM.keyword_lookup(table, "if")     #=> 10
      #   LexerKit::VM.keyword_lookup(table, "foo")    #=> 1
      def keyword_lookup(keyword_table, matched_str)
        native_keyword_lookup(keyword_table, matched_str)
      end
    end
  end
end
