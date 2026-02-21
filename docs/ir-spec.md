# LexerKit IR Specification

This document provides a formal specification for the LexerKit Intermediate Representation (IR), enabling implementation of compatible lexer engines in other languages.

## Table of Contents

1. [Overview](#1-overview)
2. [Architecture](#2-architecture)
3. [Instruction Set](#3-instruction-set)
4. [Data Structures](#4-data-structures)
5. [Binary Format](#5-binary-format)
6. [Execution Model](#6-execution-model)
7. [Serialization Format](#7-serialization-format)

---

## 1. Overview

LexerKit compiles lexer definitions into a bytecode-based IR that can be executed by a virtual machine. The IR is designed for:

- Zero allocation: Tokens are returned as `(token_id, start, length)` tuples
- Deterministic execution: DFA-based matching with no backtracking
- Portability: Binary format can be loaded by any compatible runtime

### 1.1 Design Principles

1. Hot path in native code: No Ruby object allocation during lexing
2. Byte offset addressing: All positions are byte offsets, not character offsets
3. Separation of concerns: Compilation and execution are completely separate phases

### 1.2 Token ID Reservation

Token IDs are 16-bit unsigned integers with the following reservation:

| ID Range | Name | Description |
|----------|------|-------------|
| 0 | RESERVED | Internal sentinel (never emitted) |
| 1 | INVALID | Error token (unmatched input) |
| 2-7 | RESERVED | Reserved for future use |
| 8+ | User tokens | User-defined tokens |

The VM only emits tokens with valid IDs:
- `INVALID_TOKEN_ID` (1) for error tokens
- User tokens (>= 8)

Tokens with sentinel/reserved IDs (0, 2-7) or zero length are filtered out by the runtime.

---

## 2. Architecture

```
+-----------------------------------------------------------+
|                    CompiledProgram                        |
+-----------------------------------------------------------+
| +-------------+  +-------------+  +---------------------+ |
| | Instructions|  | DFA Tables  |  |   Constant Pool     | |
| |  (bytecode) |  |(byte class) |  | (string literals)   | |
| +-------------+  +-------------+  +---------------------+ |
| +-------------+  +-------------+  +---------------------+ |
| | Jump Tables |  | Keyword     |  |   Token Names       | |
| |(byte dispatch)| |   Tables    |  |   Mode Names        | |
| +-------------+  +-------------+  +---------------------+ |
+-----------------------------------------------------------+
```

---

## 3. Instruction Set

Each instruction is 4 bytes: 1 byte opcode + 3 bytes argument (big-endian, unsigned).

### 3.1 Instruction Encoding

```
+--------+--------+--------+--------+
| opcode |  arg   |  arg   |  arg   |
| (u8)   | (u8)   | (u8)   | (u8)   |
+--------+--------+--------+--------+
          +------------------------+
            24-bit argument (big-endian)
```

### 3.1.1 Split Argument Encoding

Some opcodes split the 24-bit argument into two unsigned fields:

- 10+14 split: upper 10 bits (0-1023), lower 14 bits (0-16383).
  Used by: `DFA_RUN_IF_MATCH`, `MATCH_LITERAL_OR_JUMP`, `SET_MATCH`, `EMIT_AND_JUMP`, `LITERAL_TRIE_COMMIT`.
- 8+8 split: upper 8 bits (min byte), lower 8 bits (max byte).
  Used by: `MATCH_RANGE` (`arg = (min << 8) | max`).

### 3.2 Opcode Reference

#### DFA Operations

| Opcode | Value | Argument | Description |
|--------|-------|----------|-------------|
| `DFA_RUN` | `0x01` | table_id | Run DFA table from current position. Sets match result. |
| `DFA_RUN_IF_MATCH` | `0x02` | (dfa_id << 14) \| fail_target | Run DFA with embedded fail target. |

`DFA_RUN`: Execute DFA starting at current position. On success, advances position to end of match and sets `failed = 0` and `last_match_len`. On failure, position unchanged and `failed = 1` and `last_match_len = 0`. Zero-length matches are allowed when the start state is accepting.

`DFA_RUN_IF_MATCH`: Optimized DFA run for single-candidate regex tokens. The argument encodes the DFA table ID (10 bits, max 1024) and the fail target offset (14 bits, max 16384). On success, advances position and moves to next instruction (`pc++`). On failure, jumps directly to `fail_target`. Zero-length matches are allowed when the start state is accepting. This eliminates the need for a separate `JUMP_IF_FAIL` instruction.

#### Literal/Delimiter Operations

| Opcode | Value | Argument | Description |
|--------|-------|----------|-------------|
| `SCAN_UNTIL` | `0x10` | const_id | Scan forward until delimiter found |
| `SCAN_INDENTED_DELIM` | `0x11` | config_id | Scan for indented close delimiter (text blocks) |
| `MATCH_LITERAL` | `0x12` | const_id | Match fixed string at current position |
| `SCAN_UNTIL_ESCAPE` | `0x13` | config_id | Scan until delimiter, skipping escape sequences |
| `MATCH_RANGE` | `0x14` | (min << 8) \| max | Match single byte in range [min, max] |
| `ADVANCE_MATCH` | `0x15` | - | Advance position by `last_match_len` |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | (const_id << 14) \| fail_target | Match literal with embedded fail target |
| `LITERAL_TRIE_RUN` | `0x46` | const_id | Run literal trie from current position |

`SCAN_UNTIL`: Scans input until the delimiter string (from constant pool) is found. Advances position to just before the delimiter. If delimiter not found, advances to EOF.

`SCAN_INDENTED_DELIM`: Scans for a close delimiter that must appear at the beginning of a line with appropriate indentation. Used for multi-line text blocks like Jsonnet's `|||...|||`. The argument points to a configuration structure in the constant pool (see Section 4.5).

`MATCH_LITERAL`: Attempts to match the literal string at current position. Sets `failed` and `last_match_len` accordingly.

`SCAN_UNTIL_ESCAPE`: Scans forward to a close delimiter while skipping escape sequences. The constant pool entry encodes close/escape byte sequences (see Section 4.6).

`MATCH_RANGE`: Matches a single byte if it falls within the specified range. Sets `failed` and `last_match_len` accordingly. `arg = (min_byte << 8) | max_byte`. For matching any byte: `arg = 0x00FF`.

`ADVANCE_MATCH`: Advances `pos` by `last_match_len` without performing a new match.

`MATCH_LITERAL_OR_JUMP`: Optimized literal match for single-candidate tokens. The argument encodes the constant pool ID (10 bits, max 1024) and fail target offset (14 bits, max 16384). On success, advances position and moves to next instruction. On failure, jumps directly to `fail_target`.

`LITERAL_TRIE_RUN`: Executes a literal trie (from constant pool) to find the longest literal match. On success, advances position by the match length and sets `last_match_len`, `last_match_order`, and `last_match_ip`. The optimized VM also updates `best_match_*` and resets `pos` to `mark` (equivalent to the legacy `UPDATE_BEST` + `RESET_POS` sequence). On failure, sets `last_match_len = 0` and resets `pos` to `mark`.

#### Control Flow Operations

| Opcode | Value | Argument | Description |
|--------|-------|----------|-------------|
| `SWITCH_BYTE` | `0x20` | table_id | Branch based on next byte |
| `JUMP` | `0x21` | offset | Unconditional jump to instruction offset |
| `JUMP_IF_FAIL` | `0x23` | offset | Jump if last match failed (obsolete) |
| `JUMP_IF_EOF` | `0x24` | offset | Jump if at end of input |

`SWITCH_BYTE`: Reads next byte without advancing position, looks up in jump table, jumps to corresponding offset. If byte not in table, jumps to default offset.

#### Mode Operations

| Opcode | Value | Argument | Description |
|--------|-------|----------|-------------|
| `PUSH_MODE` | `0x30` | mode_id | Push mode onto mode stack |
| `POP_MODE` | `0x31` | - | Pop mode from stack, jump to mode start |

`Mode Stack`: Maximum depth is implementation-defined (recommended: 64). Stack underflow is an error.

#### Token Operations

| Opcode | Value | Argument | Description |
|--------|-------|----------|-------------|
| `EMIT` | `0x40` | token_id | Emit token from mark to current position |
| `EMIT_SKIP` | `0x41` | - | Advance without emitting (skip token) |
| `EMIT_ERROR` | `0x42` | token_id | Emit error token (pending token ID overrides arg) |
| `MARK` | `0x43` | - | Mark current position as token start |
| `EMIT_AND_JUMP` | `0x44` | (token_id << 14) \| jump_target | Emit token and jump in one instruction |
| `KEYWORD_LOOKUP` | `0x45` | table_id | Look up matched text in keyword table |
| `SET_MATCH_ORDER` | `0x47` | order | Set last match order (obsolete) |
| `SET_MATCH_IP` | `0x48` | offset | Set last match action offset (obsolete) |
| `CLEAR_BEST` | `0x49` | - | Clear best match tracking |
| `UPDATE_BEST` | `0x4A` | - | Update best match from last match (obsolete) |
| `RESET_POS` | `0x4B` | - | Reset position to mark (obsolete) |
| `COMMIT_BEST` | `0x4C` | offset | Jump to best action or default |
| `SET_MATCH` | `0x4D` | (order << 14) \| action_ip | Combined set match + best update + reset |
| `LITERAL_TRIE_COMMIT` | `0x4E` | (const_id << 14) \| fail_target | Combined literal trie run + commit |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | jump_target | Skip and jump in one instruction |

`EMIT`: Yields `(token_id, mark_position, current_position - mark_position)` to caller.

`EMIT_AND_JUMP`: Emits a token and jumps to the embedded target (upper 10 bits: token ID, lower 14 bits: jump target). If a pending token is set by `KEYWORD_LOOKUP`, it overrides the embedded token ID.

`KEYWORD_LOOKUP`: Looks up the text from mark to current position in the keyword table. If found, replaces the pending token ID with the keyword's token ID.

`SET_MATCH_ORDER`: Sets `last_match_order` for the current candidate. This opcode is obsolete but retained for backward compatibility with older `.lkt1` files.

`SET_MATCH_IP`: Sets `last_match_ip` to the action offset for the current candidate. This opcode is obsolete but retained for backward compatibility with older `.lkt1` files.

`CLEAR_BEST`: Resets best-match tracking (`best_match_len = 0`, `best_match_order = 0xFFFF`).

`SET_MATCH`: Combined opcode for regex candidates. The argument encodes the order (10 bits, max 1024) and action offset (14 bits, max 16384). It sets `last_match_order` and `last_match_ip`, updates `best_match_*` if better, and resets `pos` to `mark` (equivalent to `SET_MATCH_ORDER` + `SET_MATCH_IP` + `UPDATE_BEST` + `RESET_POS`).

`UPDATE_BEST`: If `last_match_len` is greater than the current best length, or if the lengths are equal and `last_match_order` is smaller, updates `best_match_len`, `best_match_order`, and `best_match_ip`. This opcode is obsolete but retained for backward compatibility with older `.lkt1` files.

`RESET_POS`: Restores the current position to `mark` to allow another candidate to be tested. This opcode is obsolete but retained for backward compatibility with older `.lkt1` files.

`COMMIT_BEST`: If a best match exists, advances `pos = mark + best_match_len` and jumps to `best_match_ip`. Otherwise, jumps to the provided default offset.

`LITERAL_TRIE_COMMIT`: Combined literal-only fast path. Clears best match, runs the literal trie, then commits:
- On match: `pos = mark + best_match_len` and jump to `best_match_ip`
- On no match: jump to `fail_target`

`EMIT_SKIP_AND_JUMP`: Combined skip-and-jump instruction. Sets `mark = pos` and jumps to target.

Emit/skip operations may halt after too many consecutive zero-length operations (see Execution Model).

### 3.3 Bytecode Optimizations and Compatibility

The compiler emits combined opcodes (`DFA_RUN_IF_MATCH`, `MATCH_LITERAL_OR_JUMP`, `EMIT_AND_JUMP`, `SET_MATCH`) to reduce instruction count. For longest-match handling, `LITERAL_TRIE_RUN` and `SET_MATCH` include the `UPDATE_BEST` + `RESET_POS` behavior. The legacy opcodes `JUMP_IF_FAIL`, `UPDATE_BEST`, `RESET_POS`, `SET_MATCH_ORDER`, and `SET_MATCH_IP` remain supported for backward compatibility with older `.lkt1` files.

#### Special Operations

| Opcode | Value | Argument | Description |
|--------|-------|----------|-------------|
| `HALT` | `0xFF` | - | Stop execution |

---

## 4. Data Structures

### 4.1 DFA Table

DFA tables use byte class compression to reduce memory usage.

```
DFATable {
    state_count:   u16          # Number of states (state 0 = dead state)
    class_count:   u16          # Number of equivalence classes
    byte_class:    [u8; 256]    # Byte → class mapping
    transitions:   [u16; state_count × class_count]  # State × class → next state
    accept_states: Map<u16, u16>  # State → token_id (reserved)
}
```

#### Execution
```
function dfa_run(table, input, pos):
    state = 1  # Start state (0 is dead state)
    last_accept_pos = -1

    while pos < input.length:
        byte = input[pos]
        class = table.byte_class[byte]
        state = table.transitions[state * class_count + class]

        if state == 0:  # Dead state
            break

        pos += 1

        if state in table.accept_states:
            last_accept_pos = pos

    if last_accept_pos >= 0:
        return (true, last_accept_pos)
    else:
        return (false, original_pos)
```

### 4.2 Jump Table

Jump tables map bytes to instruction offsets for first-byte dispatch.

```
JumpTable {
    entries:        Map<u8, u32>   # Byte → instruction offset
    default_offset: u32            # Offset for unmatched bytes
}
```

### 4.3 Keyword Table

Keyword tables map matched strings to token IDs.

```
KeywordTable {
    base_token_id: u16              # Default token ID if not a keyword
    keywords:      Map<String, u16>  # Keyword string → token_id
}
```

### 4.4 Constant Pool

String constants and binary blobs used by SCAN_UNTIL, MATCH_LITERAL, and SCAN_INDENTED_DELIM.

```
ConstantPool {
    entries: [bytes]    # Index → string or binary data
}
```

### 4.5 Text Block Configuration

Configuration structure for SCAN_INDENTED_DELIM, stored in the constant pool as a binary blob.

```
TextBlockConfig {
    version:     u8       # Format version (must be 2)
    flags:       u8       # Configuration flags
    open_len:    u16      # Length of opening delimiter (big-endian)
    close_len:   u16      # Length of close delimiter (big-endian)
    escape_len:  u16      # Length of escape sequence (big-endian)
    close:       bytes    # Close delimiter [close_len bytes]
    escape:      bytes    # Escape sequence [escape_len bytes, if has_escape]
}
```

Header size: 8 bytes (version + flags + open_len + close_len + escape_len)

Note: Tabs in indentation are not allowed and will cause lexer failure. Tabs in content are permitted.

#### Flags

| Bit | Mask | Name | Description |
|-----|------|------|-------------|
| 0 | `0x01` | has_escape | Escape sequence is present |
| 1 | `0x02` | indent_same_or_less | Close if line indent ≤ open delimiter's indent |

#### indent modes

| Mode | Flags | Description |
|------|-------|-------------|
| `:same_or_less` | `0x02` set | Close when indent ≤ open delimiter's indent (Jsonnet style) |
| `:none` | `0x02` clear | Close at any BOL position (HEREDOC style) |

### 4.6 Escape Configuration

Configuration structure for SCAN_UNTIL_ESCAPE, stored in the constant pool as a binary blob.

```
EscapeConfig {
    close_len:  u16
    escape_len: u16
    close:      bytes    # close_len bytes
    escape:     bytes    # escape_len bytes
}
```

### 4.7 Literal Trie Configuration

Literal tries are stored in the constant pool as binary blobs and used by `LITERAL_TRIE_RUN`.

```
LiteralTrie {
    node_count: u32
    edge_count: u32
    nodes: [Node; node_count]
    edges: [Edge; edge_count]
}

Node {
    edge_start: u32
    edge_count: u16
    order: u16          # Definition order (0xFFFF = no token)
    action: u32         # Action offset (0xFFFFFFFF = none)
}

Edge {
    byte: u8
    child_index: u32
}
```

Nodes reference their outgoing edges by `[edge_start, edge_count)`. Edges are stored in byte-sorted order for each node.

### 4.8 Native Loader Formats (load_from_ruby)

These in-memory formats are used by `load_from_ruby` when loading Ruby data into the native extension. They are not part of the serialized `.lkt1` or `.lkb1` formats.

```
DFATableNative {
    state_count:  u16
    class_count:  u16
    byte_class:   [u8; 256]
    transitions:  [u16; state_count × class_count]
    accept_tokens: [u16; state_count]  # 0xFFFF = non-accepting
}

JumpTableNative {
    lookup:        [u32; 256]  # Dense byte → offset table
    default_offset: u32        # Used for EOF
}
```

---

## 5. Binary Format

### 5.1 CompiledProgram Binary

All multi-byte integers are big-endian.

```
CompiledProgram Binary Format:
+----------------------------------------------+
| Magic: "LKT1" (4 bytes)                      |
+----------------------------------------------+
| Format Version: u16 (current: 3)             |
+----------------------------------------------+
| User Version: u32                            |
+----------------------------------------------+
| Token Names Section                          |
|   count: u16                                 |
|   for each: name_len: u16, name: bytes       |
+----------------------------------------------+
| Mode Names Section                           |
|   count: u16                                 |
|   for each: name_len: u16, name: bytes       |
+----------------------------------------------+
| Modes Section                                |
|   count: u16                                 |
|   for each:                                  |
|     name_len: u16, name: bytes               |
|     offset: u32                              |
+----------------------------------------------+
| Constant Pool Section                        |
|   size: u32                                  |
|   data: bytes                                |
+----------------------------------------------+
| DFA Tables Section                           |
|   count: u16                                 |
|   for each:                                  |
|     size: u32                                |
|     data: bytes                              |
+----------------------------------------------+
| Jump Tables Section                          |
|   count: u16                                 |
|   for each:                                  |
|     size: u32                                |
|     data: bytes                              |
+----------------------------------------------+
| Keyword Tables Section                       |
|   count: u16                                 |
|   for each:                                  |
|     size: u32                                |
|     data: bytes                              |
+----------------------------------------------+
| Token Metadata Section                       |
|   count: u16                                 |
|   for each: token_id: u16, json_len: u16     |
|             json: bytes                      |
+----------------------------------------------+
| Instructions Section                         |
|   count: u32                                 |
|   for each: instruction (4 bytes)            |
+----------------------------------------------+
```

### 5.2 DFA Table Binary

```
DFATable Binary Format:
+----------------------------------------------+
| state_count: u16                             |
| class_count: u16                             |
+----------------------------------------------+
| byte_class: [u8; 256]                        |
+----------------------------------------------+
| transitions: [u16; state_count * class_count]|
+----------------------------------------------+
| accept_count: u16                            |
| for each: state: u16, token_id: u16          |
+----------------------------------------------+
```

### 5.3 Jump Table Binary

```
JumpTable Binary Format:
+----------------------------------------------+
| default_offset: u32                          |
+----------------------------------------------+
| entry_count: u16                             |
| for each: byte: u8, offset: u32              |
+----------------------------------------------+
```

### 5.4 Keyword Table Binary

```
KeywordTable Binary Format:
+----------------------------------------------+
| base_token_id: u16                           |
+----------------------------------------------+
| keyword_count: u16                           |
| for each:                                    |
|   key_len: u16, key: bytes                   |
|   token_id: u16                              |
+----------------------------------------------+
```

### 5.5 Constant Pool Binary

```
ConstantPool Binary Format:
+----------------------------------------------+
| count: u16                                   |
| for each:                                    |
|   len: u16, data: bytes                      |
+----------------------------------------------+
```

---

## 6. Execution Model

### 6.1 VM State

```
VMState {
    pc:           u32      # Program counter (instruction index, called ip in implementation)
    pos:          u32      # Current byte position in input
    mark:         u32      # Marked position (token start)
    failed:       bool     # Result of last match operation (1 = failed)
    last_match_len: u32    # Length of last successful match (0 if none)
    last_match_order: u16  # Definition order for last match
    last_match_ip: u32     # Action offset for last match
    best_match_len: u32    # Length of current best match
    best_match_order: u16  # Definition order for best match
    best_match_ip: u32     # Instruction offset for best match action
    pending_token_id: u16  # Token ID to emit (may be modified by KEYWORD_LOOKUP)
    has_pending_token: bool # Whether pending_token_id is valid
    mode:         u16      # Current mode ID
    mode_sp:      u8       # Mode stack pointer
    mode_stack:   [u16]    # Stack of mode IDs
    last_emit_pos: u32     # Position at last emit/skip
    zero_progress_count: u16 # Consecutive zero-length emit/skip count
    input:        bytes    # Input buffer
}
```

### 6.2 Execution Loop

The following pseudo-code is illustrative only. It is not executable and may omit edge-case details. The C implementation is the source of truth.

Zero-progress detection: `EMIT`, `EMIT_SKIP`, `EMIT_AND_JUMP`, and `EMIT_SKIP_AND_JUMP` halt execution after `MAX_ZERO_PROGRESS_TOKENS` consecutive operations that do not advance `pos`.

```
function execute(program, input):
    state = VMState {
        pc: program.modes[:default],
        pos: 0,
        mark: 0,
        failed: true,
        last_match_len: 0,
        last_match_order: 0xFFFF,
        last_match_ip: 0,
        best_match_len: 0,
        best_match_order: 0xFFFF,
        best_match_ip: 0,
        pending_token_id: 0,
        has_pending_token: false,
        mode: 0,
        mode_sp: 0,
        mode_stack: [],
        last_emit_pos: 0,
        zero_progress_count: 0,
        input: input
    }

    while true:
        instr = program.instructions[state.pc]
        state.pc += 1

        switch instr.opcode:
            case HALT:
                return

            case MARK:
                state.mark = state.pos

            case DFA_RUN:
                (success, new_pos) = dfa_run(
                    program.dfa_tables[instr.arg],
                    state.input,
                    state.pos
                )
                if success:
                    matched = new_pos - state.pos
                    state.pos = new_pos
                    state.failed = false
                    state.last_match_len = matched
                else:
                    state.failed = true
                    state.last_match_len = 0

            case DFA_RUN_IF_MATCH:
                dfa_id = (instr.arg >> 14) & 0x3FF
                fail_target = instr.arg & 0x3FFF
                (success, new_pos) = dfa_run(
                    program.dfa_tables[dfa_id],
                    state.input,
                    state.pos
                )
                if success:
                    matched = new_pos - state.pos
                    state.pos = new_pos
                    state.failed = false
                    state.last_match_len = matched
                    # pc already incremented, continue to next instruction
                else:
                    state.failed = true
                    state.last_match_len = 0
                    state.pc = fail_target  # Jump directly to fail target

            case MATCH_LITERAL:
                literal = program.constant_pool[instr.arg]
                if input_matches(state, literal):
                    state.failed = false
                    state.pos += literal.length
                    state.last_match_len = literal.length
                else:
                    state.failed = true
                    state.last_match_len = 0

            case MATCH_LITERAL_OR_JUMP:
                const_id = (instr.arg >> 14) & 0x3FF
                fail_target = instr.arg & 0x3FFF
                literal = program.constant_pool[const_id]
                if input_matches(state, literal):
                    state.failed = false
                    state.pos += literal.length
                    state.last_match_len = literal.length
                else:
                    state.failed = true
                    state.last_match_len = 0
                    state.pc = fail_target

            case ADVANCE_MATCH:
                state.pos += state.last_match_len

            case MATCH_RANGE:
                min = (instr.arg >> 8) & 0xFF
                max = instr.arg & 0xFF
                if state.pos < input.length:
                    byte = input[state.pos]
                    if min <= byte <= max:
                        state.failed = false
                        state.pos += 1
                        state.last_match_len = 1
                    else:
                        state.failed = true
                        state.last_match_len = 0
                else:
                    state.failed = true
                    state.last_match_len = 0

            case LITERAL_TRIE_RUN:
                (success, new_pos, order, action) = trie_run(
                    program.constant_pool[instr.arg],
                    state.input,
                    state.pos
                )
                if success:
                    matched = new_pos - state.pos
                    state.pos = new_pos
                    state.failed = false
                    state.last_match_len = matched
                    state.last_match_order = order
                    state.last_match_ip = action
                    if matched > state.best_match_len or (
                        matched == state.best_match_len and order < state.best_match_order
                    ):
                        state.best_match_len = matched
                        state.best_match_order = order
                        state.best_match_ip = action
                else:
                    state.failed = true
                    state.last_match_len = 0
                state.pos = state.mark

            case SCAN_UNTIL:
                delimiter = program.constant_pool[instr.arg]
                state.pos = find_delimiter(state.input, state.pos, delimiter)

            case SCAN_UNTIL_ESCAPE:
                config = program.constant_pool[instr.arg]
                state.pos = find_delimiter_with_escape(state.input, state.pos, config)

            case SCAN_INDENTED_DELIM:
                config = parse_text_block_config(program.constant_pool[instr.arg])
                state.pos = find_indented_delimiter(
                    state.input,
                    state.pos,
                    config.close,
                    config.escape,
                    config.flags,
                    config.open_len
                )

            case SWITCH_BYTE:
                table = program.jump_tables[instr.arg]
                if state.pos < input.length:
                    byte = input[state.pos]
                    state.pc = table.entries.get(byte, table.default_offset)
                else:
                    state.pc = table.default_offset

            case JUMP:
                state.pc = instr.arg

            case JUMP_IF_FAIL:
                if state.failed:
                    state.pc = instr.arg

            case JUMP_IF_EOF:
                if state.pos >= input.length:
                    state.pc = instr.arg

            case PUSH_MODE:
                state.mode_stack.push(state.mode)
                state.mode = instr.arg
                state.pc = program.modes[instr.arg]

            case POP_MODE:
                state.mode = state.mode_stack.pop()
                state.pc = program.modes[state.mode]

            case KEYWORD_LOOKUP:
                table = program.keyword_tables[instr.arg]
                text = input[state.mark:state.pos]
                if text in table.keywords:
                    state.pending_token = table.keywords[text]
                else:
                    state.pending_token = table.base_token_id
                state.has_pending_token = true

            case SET_MATCH_ORDER:
                state.last_match_order = instr.arg

            case SET_MATCH_IP:
                state.last_match_ip = instr.arg
                if state.last_match_len > 0 and (
                    state.last_match_len > state.best_match_len or
                    (state.last_match_len == state.best_match_len and state.last_match_order < state.best_match_order)
                ):
                    state.best_match_len = state.last_match_len
                    state.best_match_order = state.last_match_order
                    state.best_match_ip = state.last_match_ip
                state.pos = state.mark

            case SET_MATCH:
                state.last_match_order = (instr.arg >> 14) & 0x3FF
                state.last_match_ip = instr.arg & 0x3FFF
                if state.last_match_len > 0 and (
                    state.last_match_len > state.best_match_len or
                    (state.last_match_len == state.best_match_len and state.last_match_order < state.best_match_order)
                ):
                    state.best_match_len = state.last_match_len
                    state.best_match_order = state.last_match_order
                    state.best_match_ip = state.last_match_ip
                state.pos = state.mark

            case CLEAR_BEST:
                state.best_match_len = 0
                state.best_match_order = 0xFFFF
                state.best_match_ip = 0

            case UPDATE_BEST:
                if state.last_match_len > 0 and (
                    state.last_match_len > state.best_match_len or
                    (state.last_match_len == state.best_match_len and state.last_match_order < state.best_match_order)
                ):
                    state.best_match_len = state.last_match_len
                    state.best_match_order = state.last_match_order
                    state.best_match_ip = state.last_match_ip

            case RESET_POS:
                state.pos = state.mark

            case COMMIT_BEST:
                if state.best_match_len > 0:
                    state.pos = state.mark + state.best_match_len
                    state.pc = state.best_match_ip
                else:
                    state.pc = instr.arg

            case EMIT:
                token_id = state.has_pending_token ? state.pending_token : instr.arg
                state.has_pending_token = false
                yield(token_id, state.mark, state.pos - state.mark)
                state.mark = state.pos
            case EMIT_AND_JUMP:
                token_id = (instr.arg >> 14) & 0x3FF
                jump_target = instr.arg & 0x3FFF
                token_id = state.has_pending_token ? state.pending_token : token_id
                state.has_pending_token = false
                yield(token_id, state.mark, state.pos - state.mark)
                state.mark = state.pos
                state.pc = jump_target

            case EMIT_SKIP:
                state.mark = state.pos

            case EMIT_ERROR:
                yield(instr.arg, state.mark, state.pos - state.mark)
                state.mark = state.pos
```

Key invariants:
- All positions are byte offsets.
- `failed` reflects the last match result; `last_match_len` is 0 on failure.
- `COMMIT_BEST` advances `pos` to `mark + best_match_len` and jumps to `best_match_ip`.
- `EMIT`/`EMIT_SKIP` update `mark = pos`.
- The Rust runtime filters emitted tokens:
  - Zero-length tokens are silently skipped (not an error).
  - Tokens with reserved IDs (0, 2-7) are silently skipped.
  - Only `INVALID_TOKEN_ID` (1) and user tokens (>= 8) are emitted.
  - This guards against malformed serialized data with invalid token IDs.

### 6.3 Mode Transitions

Modes enable context-sensitive lexing. Each mode has its own instruction sequence.

- PUSH_MODE: Pushes current mode ID to mode stack, jumps to mode's start offset
- POP_MODE: Pops mode ID from stack, jumps to that mode's start offset
  (mode stack depth is limited to 64; overflow halts execution)

Example: String parsing
```
Mode: default
  DQUOTE → push :string mode

Mode: string
  CONTENT → /[^"\\]+/
  ESCAPE  → /\\./
  DQUOTE  → pop (return to default)
```

---

## 7. Serialization Format

Serialization produces the raw CompiledProgram binary. The `.lkb1` binary container and `.lkt1` JSON container are optional wrappers used by the CLI and for distribution.

### 7.1 CompiledProgram Binary

All integers are big-endian. The compiled binary is laid out as:

```
magic[4]            = "LKT1"
format_version      u16  (current: 3)
user_version        u32

token_names:
  count             u16
  entries           [u16 length + bytes] * count

mode_names:
  count             u16
  entries           [u16 length + bytes] * count

modes:
  count             u16
  entries           [u16 name_len + name_bytes + u32 offset] * count

constant_pool:
  byte_len          u32
  bytes             constant_pool.to_binary

dfa_tables:
  count             u16
  entries           [u32 byte_len + bytes] * count

jump_tables:
  count             u16
  entries           [u32 byte_len + bytes] * count

keyword_tables:
  count             u16
  entries           [u32 byte_len + bytes] * count

token_meta:
  count             u16
  entries           [u16 token_id + u16 json_len + json_bytes] * count

instructions:
  count             u32
  entries           [4 bytes per instruction] * count
```

`token_meta` stores JSON objects per token ID. The current reader requires format version 3.

### 7.2 LKB1 Binary Container Format

The `.lkb1` container prepends a fixed header and optional TLV metadata to the raw CompiledProgram binary.
All integers are big-endian.

```
magic[4]            = "LKB1"
header_version      u16  (current: 4)
flags               u16
header_len          u32
payload_len         u32
format_version      u16  (CompiledProgram format version, current: 3)
reserved            u16  (0)
sha256              bytes[32]  (payload hash)
meta_tlv            [type: u16, len: u16, value: bytes] * n
payload             bytes[payload_len]
```

Flags (u16):
- bit0: payload compressed
- bit1: payload encrypted
- bit2: sha256 present
- bit3: meta_tlv present

TLV types:
- 0x0001: build_id (UTF-8 string)
- 0x0002: source_version (UTF-8 string)
- 0x0003: token_count (u32)
- 0x0004: mode_count (u16)
- 0x0005: instruction_count (u32)
- 0x0006: created_at (u64, UNIX epoch)
- 0x0007: generator_version (UTF-8 string)

The SHA-256 is computed over the payload only.

### 7.3 LKT1 Container Format

The lkt1 format wraps the compiled binary in a JSON container with metadata:

```json
{
  "format": "lkt1",
  "codec": "deflate+base64",
  "kind": "program",
  "table_version": 2,
  "uncompressed_len": 12345,
  "sha256": "abcd1234...",
  "data": "...base64-encoded data..."
}
```

| Field | Type | Description |
|-------|------|-------------|
| `format` | string | Always "lkt1" |
| `codec` | string | Compression codec: "deflate+base64" |
| `kind` | string | Program type: "program" |
| `table_version` | integer | Format version (current: 2) |
| `uncompressed_len` | integer | Uncompressed binary size in bytes |
| `sha256` | string | SHA-256 hash of uncompressed binary (hex) |
| `data` | string | Base64-encoded, Deflate-compressed binary |

### 7.4 Integrity Verification

When loading a `.lkt1` file:

1. Parse JSON container
2. Base64 decode → compressed bytes
3. Deflate decompress → binary
4. Verify length matches `uncompressed_len`
5. Verify SHA-256 hash matches `sha256`
6. Parse binary format

When loading a `.lkb1` file, validate `magic`, `header_version`, `format_version`, and the payload `sha256`, then parse the payload as CompiledProgram.
When loading the raw binary, validate the `magic` and `format_version` and then parse directly.

### 7.5 CLI Usage

```bash
# Compile DSL to .lkt1 (JSON container)
lexer_kit compile json_lexer.rb
# => json_lexer.lkt1

# Compile DSL to .lkb1 (binary container)
lexer_kit compile json_lexer.rb -o json_lexer.lkb1

# Compile with custom output path
lexer_kit compile json_lexer.rb -o output.lkt1
```

### 7.6 Loading

```ruby
# Load from current working directory
program = LexerKit.load_lexer("json_lexer.lkt1")
program = LexerKit.load_lexer("json_lexer.lkb1")

# Load with explicit path base
program = LexerKit.load_lexer(File.expand_path("lexers/json_lexer.lkt1", __dir__))
program = LexerKit.load_lexer(File.expand_path("lexers/json_lexer.lkb1", __dir__))

# Low-level binary API
binary = compiled_program.to_binary
program = LexerKit::IR::CompiledProgram.from_binary(binary)
```

### 7.7 Path Resolution

`LexerKit.load_lexer` accepts a single `path` argument.
Relative paths are resolved from the current working directory (`Dir.pwd`).
For library code, build an absolute path with `File.expand_path(..., __dir__)`:

```ruby
# In lib/my_gem/parser.rb:

# Loads lib/my_gem/json.lkt1
LexerKit.load_lexer(File.expand_path("json.lkt1", __dir__))
# Loads lib/my_gem/json.lkb1
LexerKit.load_lexer(File.expand_path("json.lkb1", __dir__))

# Loads lib/my_gem/lexers/json.lkt1
LexerKit.load_lexer(File.expand_path("lexers/json.lkt1", __dir__))
# Loads lib/my_gem/lexers/json.lkb1
LexerKit.load_lexer(File.expand_path("lexers/json.lkb1", __dir__))

# Loads data/lexers/json.lkt1 (from lib/my_gem/)
LexerKit.load_lexer(File.expand_path("../../data/lexers/json.lkt1", __dir__))
# Loads data/lexers/json.lkb1 (from lib/my_gem/)
LexerKit.load_lexer(File.expand_path("../../data/lexers/json.lkb1", __dir__))
```

---

## Appendix A: Opcode Summary

| Opcode | Value | Category | Description |
|--------|-------|----------|-------------|
| `DFA_RUN` | `0x01` | DFA | Run DFA table |
| `DFA_RUN_IF_MATCH` | `0x02` | DFA | Run DFA with embedded fail target |
| `SCAN_UNTIL` | `0x10` | Literal | Scan until delimiter |
| `SCAN_INDENTED_DELIM` | `0x11` | Literal | Scan for indented close delimiter |
| `MATCH_LITERAL` | `0x12` | Literal | Match fixed string |
| `SCAN_UNTIL_ESCAPE` | `0x13` | Literal | Scan until delimiter with escape |
| `MATCH_RANGE` | `0x14` | Literal | Match byte range |
| `ADVANCE_MATCH` | `0x15` | Literal | Advance position by last match |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | Literal | Match literal with embedded fail target |
| `LITERAL_TRIE_RUN` | `0x46` | Literal | Run literal trie |
| `SWITCH_BYTE` | `0x20` | Control | Branch on byte value |
| `JUMP` | `0x21` | Control | Unconditional jump |
| `JUMP_IF_FAIL` | `0x23` | Control | Conditional jump (obsolete) |
| `JUMP_IF_EOF` | `0x24` | Control | Jump at EOF |
| `PUSH_MODE` | `0x30` | Mode | Push mode to stack |
| `POP_MODE` | `0x31` | Mode | Pop mode from stack |
| `EMIT` | `0x40` | Token | Emit token |
| `EMIT_SKIP` | `0x41` | Token | Skip (no emit) |
| `EMIT_ERROR` | `0x42` | Token | Emit error token |
| `MARK` | `0x43` | Token | Mark position |
| `EMIT_AND_JUMP` | `0x44` | Token | Emit token and jump |
| `KEYWORD_LOOKUP` | `0x45` | Token | Lookup keyword |
| `SET_MATCH_ORDER` | `0x47` | Token | Set last match order (obsolete) |
| `SET_MATCH_IP` | `0x48` | Token | Set last match action (obsolete) |
| `CLEAR_BEST` | `0x49` | Token | Clear best match tracking |
| `UPDATE_BEST` | `0x4A` | Token | Update best match (obsolete) |
| `RESET_POS` | `0x4B` | Token | Reset position to mark (obsolete) |
| `COMMIT_BEST` | `0x4C` | Token | Commit best match |
| `SET_MATCH` | `0x4D` | Token | Combined set match + best update + reset |
| `LITERAL_TRIE_COMMIT` | `0x4E` | Token | Literal trie commit |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | Token | Skip and jump |
| `HALT` | `0xFF` | Special | Stop execution |

---

## Appendix B: Implementation Notes

### B.1 Performance Considerations

1. First-byte dispatch: Use SWITCH_BYTE for O(1) token type determination
2. Byte class compression: Reduces DFA table size by 60-80%
3. Longest match: DFA tracks last accepting state for correct greedy matching
4. No allocation: Token text extracted only when needed via byte slicing

### B.2 Error Handling

- Unmatched input: MATCH_RANGE with (0, 255) matches any byte for error recovery
- Error token: EMIT_ERROR emits a token for the current match; the compiler emits MATCH_RANGE first, so the default error token is one byte (pending token ID can override)
- Continuation: After error, execution continues from next byte

### B.3 Limits

| Limit | Recommended Value |
|-------|-------------------|
| Mode stack depth | 64 |
| Token name length | 65535 bytes |
| Constant string length | 65535 bytes |
| DFA states | 65535 |
| Instructions | 16777215 (24-bit) |

---

## Revision History

| Version | Date | Changes |
|---------|------|---------|
| 1.0 | 2026-01 | Initial specification |
| 1.1 | 2026-01 | Added `DFA_RUN_IF_MATCH` opcode with embedded fail target |
| 1.2 | 2026-01 | Documented bytecode optimizations, new combined opcodes, and obsolete legacy opcodes |
| 1.3 | 2026-01 | Added token ID reservation (Section 1.2) and token filtering specification |
