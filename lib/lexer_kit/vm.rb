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
    # VM state structure for opcode-level testing.
    #
    # This immutable structure represents the complete state of the VM
    # at any point during execution. It's used for testing individual
    # opcode handlers in debug builds.
    #
    # @example
    #   state = LexerKit::VM::State.initial
    #   state = state.with(pos: 5, mark: 3)
    #
    State = Data.define(
      :pos,              # Current position in input
      :mark,             # Mark position for token start
      :ip,               # Instruction pointer
      :mode,             # Current mode index
      :mode_sp,          # Mode stack pointer
      :mode_stack,       # Mode stack array
      :last_match_len,   # Length of last match
      :last_match_order, # Order of last match (for priority)
      :last_match_ip,    # Jump target for last match
      :best_match_len,   # Length of best match so far
      :best_match_order, # Order of best match
      :best_match_ip,    # Jump target for best match
      :failed,           # Whether last operation failed
      :pending_token_id, # Pending token ID from keyword lookup
      :has_pending_token, # Whether pending_token_id is valid
      # Zero-progress detection (infinite loop prevention)
      :last_emit_pos, # Position at last emit operation
      :zero_progress_count, # Consecutive zero-length operations
      # Emission info (nil if no token was emitted)
      :emitted_token_id, # Token ID that was emitted
      :emitted_start,    # Start position of emitted token
      :emitted_length,   # Length of emitted token
      :return_code       # Return code: :continue, :emit, :halt
    ) do
      # Create an initial VM state with all fields at their default values.
      #
      # @return [State] A new state with default values
      def self.initial
        new(
          pos: 0,
          mark: 0,
          ip: 0,
          mode: 0,
          mode_sp: 0,
          mode_stack: Array.new(64, 0),
          last_match_len: 0,
          last_match_order: 0xFFFF,
          last_match_ip: 0,
          best_match_len: 0,
          best_match_order: 0xFFFF,
          best_match_ip: 0,
          failed: false,
          pending_token_id: 0,
          has_pending_token: false,
          last_emit_pos: 0,
          zero_progress_count: 0,
          emitted_token_id: nil,
          emitted_start: nil,
          emitted_length: nil,
          return_code: :continue
        )
      end

      # Create a State from a hash (as returned by C extension).
      #
      # @param h [Hash] Hash with symbol keys
      # @return [State] A new state
      def self.from_hash(h)
        new(**h.transform_keys(&:to_sym))
      end

      # Check if a token was emitted by the opcode.
      #
      # @return [Boolean] true if a token was emitted
      def emitted?
        !emitted_token_id.nil?
      end
    end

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

      # Execute a single opcode and return the resulting state.
      #
      # This method uses table-driven dispatch and is always available.
      # It allows testing individual opcode handlers without running
      # the full VM loop.
      #
      # @param opcode [Integer] Opcode value (e.g., LexerKit::IR::Opcode::MARK)
      # @param state [State] Input VM state
      # @param input [String] Input bytes
      # @param arg [Integer] Opcode argument (default: 0)
      # @param program [CompiledProgram, nil] Program for context-dependent opcodes
      # @return [State] Output VM state after executing the opcode
      # Unknown opcodes return a state with return_code == :halt.
      #
      # @example
      #   state = LexerKit::VM::State.initial.with(pos: 5, mark: 0)
      #   result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MARK, state: state, input: "")
      #   result.mark #=> 5
      #
      def execute_opcode(opcode, state:, input:, arg: 0, program: nil)
        result_hash = native_execute_opcode(opcode, state.to_h, input.b, arg, program)
        State.from_hash(result_hash)
      end
    end
  end
end
