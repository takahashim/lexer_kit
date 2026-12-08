# frozen_string_literal: true

module LexerKit
  module IR
    # Opcode definitions for the LexerKit VM
    module Opcode
      # DFA operations
      DFA_RUN = 0x01 # Run DFA table, arg = table_id
      # Optimized DFA run for single-candidate regex tokens.
      # Argument encoding: (dfa_id << 14) | fail_target (10+14 bits)
      # On success: advance position, move to next instruction
      # On failure: jump directly to fail_target
      DFA_RUN_IF_MATCH = 0x02

      # Delimiter/literal operations
      SCAN_UNTIL = 0x10 # Scan until delimiter, arg = const_id
      MATCH_LITERAL = 0x12 # Match fixed string, arg = const_id
      SCAN_UNTIL_ESCAPE = 0x13 # Scan until delimiter with escape, arg = config_id
      MATCH_RANGE = 0x14 # Match byte range, arg = (min << 8) | max
      # Optimized literal matching with embedded failure jump target.
      # Argument encoding: (const_id << 14) | fail_target (10+14 bits)
      # On success: advance position, move to next instruction
      # On failure: jump directly to fail_target
      MATCH_LITERAL_OR_JUMP = 0x16
      # A scan_until candidate, from its open through its close or the end of the input, like DFA_RUN.
      # arg = const_id of [u16 open_len][u16 close_len][u16 escape_len][open][close][escape]
      SCAN_UNTIL_MATCH = 0x17
      # Record the scan_until token just chosen as unclosed if the input ended before its close.
      # Argument encoding: (token_id << 14) | const_id of the config (10+14 bits)
      SCAN_UNTIL_UNCLOSED = 0x18

      # Branch/control operations
      SWITCH_BYTE     = 0x20  # Branch on next byte, arg = jump_table_id
      JUMP            = 0x21  # Unconditional jump, arg = offset
      JUMP_IF_EOF     = 0x24  # Jump if at EOF, arg = offset

      # Mode operations
      PUSH_MODE       = 0x30  # Push mode to stack, arg = mode_id
      POP_MODE        = 0x31  # Pop mode from stack

      # Token operations
      EMIT            = 0x40  # Emit token, arg = token_id
      EMIT_SKIP       = 0x41  # Skip (advance without emit)
      EMIT_ERROR      = 0x42  # Emit error token, arg = error_id
      MARK            = 0x43  # Mark current position
      # Optimized EMIT + JUMP for common token emission pattern.
      # Argument encoding: (token_id << 14) | jump_target (10+14 bits)
      EMIT_AND_JUMP   = 0x44
      KEYWORD_LOOKUP  = 0x45  # Keyword lookup, arg = keyword_table_id
      LITERAL_TRIE_RUN = 0x46 # Run literal trie, arg = const_id
      CLEAR_BEST      = 0x49  # Clear best match tracking
      COMMIT_BEST     = 0x4C  # Commit best match, arg = default offset
      # Optimized regex candidate matching with embedded action target.
      # Argument encoding: (order << 14) | action_ip (10+14 bits)
      SET_MATCH       = 0x4D
      # Optimized CLEAR_BEST + LITERAL_TRIE_RUN + COMMIT_BEST for literal-only matching.
      # Argument encoding: (const_id << 14) | fail_target (10+14 bits)
      # On match: jump to best match action IP
      # On no match: jump to fail_target
      LITERAL_TRIE_COMMIT = 0x4E
      # Optimized EMIT_SKIP + JUMP for skipped token pattern.
      # Argument encoding: jump_target (24 bits)
      EMIT_SKIP_AND_JUMP = 0x4F

      # Special
      HALT = 0xFF # Stop execution

      # Opcode metadata
      NAMES = {
        DFA_RUN => "DFA_RUN",
        DFA_RUN_IF_MATCH => "DFA_RUN_IF_MATCH",
        SCAN_UNTIL => "SCAN_UNTIL",
        MATCH_LITERAL => "MATCH_LITERAL",
        SCAN_UNTIL_ESCAPE => "SCAN_UNTIL_ESCAPE",
        SCAN_UNTIL_MATCH => "SCAN_UNTIL_MATCH",
        SCAN_UNTIL_UNCLOSED => "SCAN_UNTIL_UNCLOSED",
        MATCH_RANGE => "MATCH_RANGE",
        MATCH_LITERAL_OR_JUMP => "MATCH_LITERAL_OR_JUMP",
        SWITCH_BYTE => "SWITCH_BYTE",
        JUMP => "JUMP",
        JUMP_IF_EOF => "JUMP_IF_EOF",
        PUSH_MODE => "PUSH_MODE",
        POP_MODE => "POP_MODE",
        EMIT => "EMIT",
        EMIT_SKIP => "EMIT_SKIP",
        EMIT_ERROR => "EMIT_ERROR",
        MARK => "MARK",
        EMIT_AND_JUMP => "EMIT_AND_JUMP",
        KEYWORD_LOOKUP => "KEYWORD_LOOKUP",
        LITERAL_TRIE_RUN => "LITERAL_TRIE_RUN",
        CLEAR_BEST => "CLEAR_BEST",
        COMMIT_BEST => "COMMIT_BEST",
        SET_MATCH => "SET_MATCH",
        LITERAL_TRIE_COMMIT => "LITERAL_TRIE_COMMIT",
        EMIT_SKIP_AND_JUMP => "EMIT_SKIP_AND_JUMP",
        HALT => "HALT"
      }.freeze

      def self.name(opcode)
        NAMES[opcode] || "UNKNOWN(0x#{opcode.to_s(16)})"
      end
    end
  end
end
