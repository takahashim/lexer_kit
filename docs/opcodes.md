# Opcode Quick Reference

This document is a quick lookup for opcode names, values, and arguments.
For full behavior and execution details, see `docs/ir-spec.md`.

## Categories

| Range | Category |
|-------|----------|
| 0x01-0x0F | DFA |
| 0x10-0x1F | Delimiter/Literal |
| 0x20-0x2F | Control |
| 0x30-0x3F | Mode |
| 0x40-0x4F | Token |
| 0xFF | Special |

## Opcode List

| Opcode | Value | Argument | Summary |
|--------|-------|----------|---------|
| `DFA_RUN` | `0x01` | table_id | Run DFA from current position |
| `DFA_RUN_IF_MATCH` | `0x02` | (dfa_id << 14) \| fail_target | Run DFA with embedded fail target |
| `SCAN_UNTIL` | `0x10` | const_id | Scan forward until delimiter |
| `SCAN_INDENTED_DELIM` | `0x11` | config_id | Scan for indented close delimiter |
| `MATCH_LITERAL` | `0x12` | const_id | Match fixed string |
| `SCAN_UNTIL_ESCAPE` | `0x13` | config_id | Scan until delimiter with escape |
| `MATCH_RANGE` | `0x14` | (lo << 8) \| hi | Match byte range |
| `ADVANCE_MATCH` | `0x15` | - | Advance by last_match_len |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | (const_id << 14) \| fail_target | Match literal with embedded fail target |
| `SWITCH_BYTE` | `0x20` | table_id | Branch on current byte |
| `JUMP` | `0x21` | offset | Unconditional jump |
| `JUMP_IF_FAIL` | `0x23` | offset | Jump if failed |
| `JUMP_IF_EOF` | `0x24` | offset | Jump at EOF |
| `PUSH_MODE` | `0x30` | mode_id | Push mode and jump |
| `POP_MODE` | `0x31` | - | Pop mode and jump |
| `EMIT` | `0x40` | token_id | Emit token |
| `EMIT_SKIP` | `0x41` | - | Skip without emit |
| `EMIT_ERROR` | `0x42` | token_id | Emit error token |
| `MARK` | `0x43` | - | Mark current position |
| `EMIT_AND_JUMP` | `0x44` | (token_id << 14) \| jump_target | Emit and jump |
| `KEYWORD_LOOKUP` | `0x45` | table_id | Keyword table lookup |
| `LITERAL_TRIE_RUN` | `0x46` | const_id | Run literal trie |
| `SET_MATCH_ORDER` | `0x47` | order | Set last match order (obsolete) |
| `SET_MATCH_IP` | `0x48` | offset | Set last match action (obsolete) |
| `CLEAR_BEST` | `0x49` | - | Clear best match |
| `UPDATE_BEST` | `0x4A` | - | Update best match (obsolete) |
| `RESET_POS` | `0x4B` | - | Reset pos to mark (obsolete) |
| `COMMIT_BEST` | `0x4C` | offset | Commit best match |
| `SET_MATCH` | `0x4D` | (order << 14) \| action_ip | Combined set match + best update + reset |
| `LITERAL_TRIE_COMMIT` | `0x4E` | (const_id << 14) \| fail_target | Literal trie run + commit |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | jump_target | Skip and jump |
| `HALT` | `0xFF` | - | Stop execution |

## Notes

- DFA opcodes allow zero-length matches when the start state is accepting.
- Emit/skip opcodes may halt after too many consecutive zero-length operations.
- Obsolete opcodes remain for `.lkt1` backward compatibility.

