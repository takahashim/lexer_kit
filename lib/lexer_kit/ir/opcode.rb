# frozen_string_literal: true

module LexerKit
  module IR
    # Opcode definitions for the LexerKit VM
    module Opcode
      # DFA operations
      DFA_RUN         = 0x01 # Run DFA table, arg = table_id
      # Optimized DFA run for single-candidate regex tokens.
      # Argument encoding: (dfa_id << 14) | fail_target (10+14 bits)
      # On success: advance position, move to next instruction
      # On failure: jump directly to fail_target
      DFA_RUN_IF_MATCH = 0x02

      # Delimiter/literal operations
      SCAN_UNTIL      = 0x10  # Scan until delimiter, arg = const_id
      SCAN_INDENTED_DELIM = 0x11  # Scan indented delimiter, arg = const_id
      MATCH_LITERAL   = 0x12  # Match fixed string, arg = const_id
      SCAN_UNTIL_ESCAPE = 0x13  # Scan until delimiter with escape, arg = config_id
      MATCH_RANGE     = 0x14  # Match byte range, arg = (min << 8) | max
      ADVANCE_MATCH   = 0x15  # Advance pos by last_match_len
      # Optimized MATCH_LITERAL + JUMP_IF_FAIL for literal token matching.
      # Argument encoding: (const_id << 14) | fail_target (10+14 bits)
      # On success: advance position, move to next instruction
      # On failure: jump directly to fail_target
      MATCH_LITERAL_OR_JUMP = 0x16

      # Branch/control operations
      SWITCH_BYTE     = 0x20  # Branch on next byte, arg = jump_table_id
      JUMP            = 0x21  # Unconditional jump, arg = offset
      # Obsolete: replaced by DFA_RUN_IF_MATCH / MATCH_LITERAL_OR_JUMP
      # Kept for backward compatibility with old .lkt1 files
      JUMP_IF_FAIL    = 0x23  # Jump if last match failed, arg = offset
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
      # Obsolete: replaced by SET_MATCH
      # Kept for backward compatibility with old .lkt1 files
      SET_MATCH_ORDER = 0x47  # Set last match order, arg = order
      SET_MATCH_IP    = 0x48  # Set last match action offset, arg = offset
      CLEAR_BEST      = 0x49  # Clear best match tracking
      # Obsolete: absorbed into LITERAL_TRIE_RUN and SET_MATCH_IP
      # Kept for backward compatibility with old .lkt1 files
      UPDATE_BEST     = 0x4A  # Update best match from last match
      RESET_POS       = 0x4B  # Reset position to mark
      COMMIT_BEST     = 0x4C  # Commit best match, arg = default offset
      # Optimized SET_MATCH_ORDER + SET_MATCH_IP for regex candidate matching.
      # Argument encoding: (order << 14) | action_ip (10+14 bits)
      # Includes UPDATE_BEST + RESET_POS internally.
      SET_MATCH       = 0x4D
      # Optimized CLEAR_BEST + LITERAL_TRIE_RUN + COMMIT_BEST for literal-only matching.
      # Argument encoding: (const_id << 14) | fail_target (10+14 bits)
      # On match: jump to best match action IP
      # On no match: jump to fail_target
      LITERAL_TRIE_COMMIT = 0x4E
      # Optimized EMIT_SKIP + JUMP for skipped token pattern.
      # Argument encoding: jump_target (24 bits)
      EMIT_SKIP_AND_JUMP = 0x4F

      # Obsolete opcodes (kept for backward compatibility with old .lkt1 files)
      OBSOLETE = [JUMP_IF_FAIL, UPDATE_BEST, RESET_POS, SET_MATCH_ORDER, SET_MATCH_IP].freeze

      # Special
      HALT            = 0xFF # Stop execution

      # Opcode metadata
      NAMES = {
        DFA_RUN => "DFA_RUN",
        DFA_RUN_IF_MATCH => "DFA_RUN_IF_MATCH",
        SCAN_UNTIL => "SCAN_UNTIL",
        SCAN_INDENTED_DELIM => "SCAN_INDENTED_DELIM",
        MATCH_LITERAL => "MATCH_LITERAL",
        SCAN_UNTIL_ESCAPE => "SCAN_UNTIL_ESCAPE",
        MATCH_RANGE => "MATCH_RANGE",
        ADVANCE_MATCH => "ADVANCE_MATCH",
        MATCH_LITERAL_OR_JUMP => "MATCH_LITERAL_OR_JUMP",
        SWITCH_BYTE => "SWITCH_BYTE",
        JUMP => "JUMP",
        JUMP_IF_FAIL => "JUMP_IF_FAIL",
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
        SET_MATCH_ORDER => "SET_MATCH_ORDER",
        SET_MATCH_IP => "SET_MATCH_IP",
        CLEAR_BEST => "CLEAR_BEST",
        UPDATE_BEST => "UPDATE_BEST",
        RESET_POS => "RESET_POS",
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
