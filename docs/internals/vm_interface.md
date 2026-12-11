# VM Interface Specification

This document defines the interface boundary between Ruby and the native VM implementation.

## Overview

The LexerKit VM executes compiled lexer programs (bytecode) to tokenize input. The interface is designed to:

1. Be implementation-agnostic (C, Rust, or other languages can implement the VM)
2. Minimize Ruby boundary crossings for performance
3. Provide clear contracts for each operation

## Entry Points

### CompiledProgram#lowlevel_each(bytes)

The main entry point for lexing input.

```ruby
# @param bytes [String] Input (read as bytes)
# @yield [token_id, start, len] For each token
# @return [nil], or an Enumerator without a block
program.lowlevel_each(input) do |token_id, start, len|
  # token_id: Integer
  # start: Integer (byte offset in input)
  # len: Integer (byte length of token)
end
```

**Behavior:**
- Lexes the whole input first, then yields each token, so the block may lex again
- Handles mode stack internally
- Raises `LexerKit::VMError` (and yields nothing) if the VM stops on an error
- Inputs of 64 KiB or more are copied and lexed with the GVL released

### Runner

Streaming interface. `CompiledProgram#stream` returns a Runner that wraps the
underlying Rust-defined `LexStream`.

```ruby
runner = program.stream(input)
until runner.eof?
  puts "Token: #{runner.token_id} at #{runner.start}..#{runner.start + runner.len}"
  runner.advance
end
```

**Methods:**
- `#advance` - Consume the current token and advance to the next token
- `#token_id` - Current token ID (Integer)
- `#start` - Token start position (Integer)
- `#len` - Token length (Integer)
- `#eof?` - True if at end of input
- `#peek_token_id(n = 1)`, `#peek_start(n = 1)`, `#peek_len(n = 1)` - Lookahead accessors
- `#line_col`, `#line_col_at(offset)` - Line and column, in the unit given by `column:` of `CompiledProgram#stream` (`:byte` or `:char`). Computed in Rust (`lexer_kit_core::position`) by `LexStream#line_col(unit)` and `LexStream#line_col_at(offset, unit)` (unit 0: bytes, 1: UTF-8 characters)
- `Runner#make_token` - Convenience helper via `Core::Source`

## Internal VM Helpers

The native VM helper functions are not currently exposed as public Ruby APIs.
Tests and debug tools should rely on the compiled program interfaces instead.

## Error Handling

### LexerKit::VMError

Raised when the VM stops on an error. No tokens are returned.
- Mode stack overflow (exceeds 64 levels)
- 10,000 instructions without consuming input, or 100 tokens in a row that end at the same position
- An unknown opcode or a jump target outside the program

### LexerKit::InvalidBinaryError

Raised when a program binary does not decode, by `CompiledProgram.from_binary` or by the native extension:
- Bad magic, an unsupported format version, truncation or trailing bytes
- A table or value that the format does not allow (for example, a mode list out of mode ID order)

`.lkb1` and `.lkt1` loaders report the same problems as `LexerKit::IntegrityError`.

### TypeError

Raised when a native method gets an argument that is not a String (or, for offsets, not an Integer). Nothing is converted with `to_str` or `to_int`.

### NativeExtensionError

Raised when the Rust extension is not loaded. The message says why it did not load.

### LexerKit::InternalError

Raised for a panic inside the native extension, which is a bug in the extension. It is a child of `Exception`, so `rescue => e` does not catch it.

## Thread Safety

Multiple threads can lex with the same compiled program at once: the decoded
program is immutable after loading. Inputs of 64 KiB or more are lexed with the
GVL released, on a copy of the input, so other Ruby threads run meanwhile.
`LexStream` has no constructor; make one with `CompiledProgram#stream`.

## Memory Limits

| Resource | Limit | Notes |
|----------|-------|-------|
| Mode stack | 64 levels | `VMError` on overflow |
| Steps without consuming input | 10,000 | `VMError`; prevents infinite loops |
| DFA states | 65,535 | uint16_t limit |
| Token IDs | 65,535 | uint16_t limit |
| Instruction count | 16,777,215 | 24-bit instruction address limit |
| Input size | platform-dependent | `usize` limit |

## Encoding

All input is treated as raw bytes (ASCII-8BIT). The VM does not interpret
character encodings. Token boundaries are byte offsets, not character offsets.

For UTF-8 text, DFA patterns handle multi-byte sequences through explicit
byte class mappings.
