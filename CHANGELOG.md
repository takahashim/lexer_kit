# Changelog

## Unreleased

### Breaking changes

- A `\b` outside a character class now raises `LexerKit::ParseError` at compile time, like `\B`: a word boundary depends on the byte before the match position, so the lexing semantics cannot express it. Before, it was silently read as a backspace. Inside a character class, `[\b]` is still a backspace; write `\x08` for a backspace outside a class. Patterns that compiled before will fail to compile.
- `LexerKit.utf8_range` validates its ranges at call time and raises `LexerKit::BuildError` there: a reversed range, an exclusive range, a multi-character endpoint, and ranges that contain no Unicode scalar value (only codepoints outside 0..0x10FFFF, or only surrogates) are now definition errors at the call site. Before, some of these raised a bare `ArgumentError`, and others failed at compile time with a misleading message. Endpoints outside the scalar range are clipped, as before.

## v0.9.0

### Added

- `stream(input, column: :char)` counts the columns of `Runner#line_col` in UTF-8 characters instead of bytes. The input must be UTF-8 or US-ASCII. The default, `column: :byte`, counts bytes as before.
- `Runner#line_col_at(byte_offset)` gives the line and column of any byte offset in the input, its end included.
- `CompiledProgram#lowlevel_all(input)` returns every token as one flat Array of Integers, `[token_id, start, length, ...]`: one native call, and no object besides the Array.

### Changed

- `Runner#line_col` is computed in Rust, from a table of line starts made once per stream. It no longer builds `Core::Source`'s line index, which scanned the input in Ruby: lexing a template and asking the position of each token takes about a sixth of the time it did.
- `Runner#text`, `#token_name`, `#error?` and `#peek_token_name` call the native stream fewer times: `Runner` keeps the input String, which is frozen.

### Fixed

- The memory a stream holds outside Ruby's heap (its tokens, the modes at the end of the input and the table of line starts) is reported to the GC. Before, making streams of large inputs did not count towards a collection.
- `Runner#line_col_at` raises `IndexError`, not `RangeError`, for an offset too large for a 64-bit integer.

## v0.8.0

The behavior follows the definition of the lexing semantics in `docs/semantics.ja.md`. Several changes break definitions or results that worked before.

### Changed

- The copy of Nupur is v0.20.0, taken from its own repository (https://github.com/takahashim/nupur) instead of Makiri.
- A keyword belongs to the mode it is written in, and renames only tokens of that mode. A keyword written outside any `mode` belongs to `default`. Before, every keyword applied to the tokens of every mode, so the contents of a string mode could become a keyword.
- `delimited` needs a block, which defines its inner mode `<name>_inner`. The blockless form and the `pop:` option are removed: write a `scan_until`, or push a mode of your own.
- `compile` raises `LexerKit::BuildError` for more definitions: a keyword given twice in one mode, a keyword with the name of a token, an empty keyword, a keyword that no token of a Regexp pattern in its mode matches whole, a pattern that matches only the empty string or nothing, a token with both `push:` and `pop:`, a `mode` named as the inner mode of a `delimited`, two `delimited` of one name (even in different modes, which shared one inner mode before), tokens of one name with different `meta`, a Regexp whose encoding is not UTF-8, US-ASCII or BINARY, an empty `close:` or `delimiter:`, and an `escape:` that is not longer than its delimiter or neither starts nor ends with it.
- A keyword is compared as bytes, and may be a String in any encoding.
- A regex count quantifier with no count, `{}` or `{,}`, raises `LexerKit::ParseError`. Ruby reads these as literal text; `{,}` was read as `*` before.
- A `scan_until` token runs from its open delimiter through its close, both included, and is given even when the contents are empty. It competes with the other tokens by the length of the whole token, so `/* a */` is a comment even beside a token of `/[*\/]+/`. Before, the token was only the contents, none was given for empty contents, and the open delimiter alone competed with the other tokens.
- `scan_until` no longer adds tokens and modes of its own to `token_names` and `mode_names`.
- `Builder#keywords` (a Hash of every keyword to its name) is removed, since keywords now belong to modes. Read `builder.mode_defs[mode].keywords`, an Array of `Builder::KeywordDef` with `name` and `value`.
- The text of a token from `tokenize` is a String in the encoding of the input, as `stream` gives it. It was BINARY before. A token that starts or ends inside a character gives a String that is not `valid_encoding?`. `Core::Source#text` and `#line_slice` also give the input's encoding, and a diagnostic places its caret by characters.
- `compile` and `CompiledProgram.from_binary` return a frozen program, already loaded into the native extension. One program may be used from several threads at once. Before, the returned program was not frozen, so its native program could be reloaded while another thread was lexing with it.
- The program binary is format version 5, with two new instructions, `SCAN_UNTIL_MATCH` and `SCAN_UNTIL_UNCLOSED`. Binaries of versions 3 and 4 (lexer_kit 0.7 and earlier) are no longer read: a version 4 program would run with the old meaning of `scan_until` and keywords. Compile the definition again. lexer_kit 0.7 and earlier cannot load version 5 binaries.

### Added

- `stream` tells the state at the end of the input: `Runner#end_modes` gives the modes still pushed, and `Runner#unclosed` the name of the `scan_until` whose close the input ended before.
- An input to `stream` of 2 GiB or more raises `LexerKit::VMError` instead of `RuntimeError`.

### Fixed

- A pattern that can match the empty string, when it is the only token for the next byte, now matches nothing where it matches only the empty string, and the byte becomes `INVALID`. Before, lexing failed with `VMError` (no progress).
- An empty alternative or an empty group in a regex matches the empty sequence, as in Ruby. `/(a|)b/` matched nothing at `b`, and `/()a/` matched nothing at all.
- `tokenize` and `lowlevel_each` raise `TypeError` for an input that is not a String, as `stream` does and as documented. They raised `NoMethodError` before.

## v0.7.0

### Changed

- The program binary (`CompiledProgram#to_binary`, the payload of `.lkb1` and `.lkt1`) is now format version 4: constant lengths are u32 instead of u16. Version 3 artifacts made by lexer_kit 0.6 and earlier still load. lexer_kit 0.6 and earlier cannot load version 4 artifacts.
- The VM core is a separate crate, `lexer_kit_core`, with no dependency on Ruby. The native extension receives the program binary and decodes it in Rust instead of building the tables from a Ruby Hash.
- The native extension is written on Nupur, the Ruby binding layer of Makiri, copied into `vendor/nupur`, instead of magnus and raw rb-sys. Building from source needs Rust 1.95 or later.
- Inputs of 64 KiB or more are lexed with the GVL released, so other Ruby threads run meanwhile. The input is copied first; the caller's String is not locked.
- `lowlevel_each` collects every token before it runs the block, so the block may lex again or reload the program. `tokenize` takes the tokens as one flat Array from the extension.
- The native methods take only a String: an object that merely responds to `to_str` raises `TypeError`.
- A program binary that does not decode raises `LexerKit::InvalidBinaryError`, from `CompiledProgram.from_binary` and from the native extension alike. Before, the error was `ArgumentError`, and a corrupted binary could also raise `NoMethodError` or `JSON::ParserError`.
- `LexerKit::LexStream.create` is removed. Make a stream with `CompiledProgram#stream`.
- `lowlevel_each` without a block returns an Enumerator (it raised `LocalJumpError` when there were tokens).
- `stream` keeps a copy of an unfrozen input, so changing the caller's String afterwards no longer changes the stream's tokens and text.
- `NativeExtensionError` says why the extension did not load.
- Defining a mode again, `mode :default` included, adds to it instead of dropping the tokens defined before. Token, mode and keyword names given as Strings become Symbols.
- `compile` checks more of the definition and raises `LexerKit::BuildError` for: a pattern that is neither a String nor a Regexp, an empty literal, a mode with no tokens, other tokens beside a `delimited` token in its mode, `:INVALID` as a keyword and a version outside 0 to 4,294,967,295. Each of these used to compile into a lexer that silently ignored tokens or failed later.
- `compile` raises `LexerKit::CompileError` for a definition that does not fit the program binary, with or without the native extension. `IR::Instruction#to_binary` raises `ArgumentError` for an opcode or operand that does not fit, instead of truncating it.
- Regular expressions with syntax the DFA does not support raise `LexerKit::ParseError` instead of compiling into a different pattern: unknown letter or digit escapes (`\h`, `\A`, `\z`, `\1`, `\p{...}`), `^` and `$` (which made the token never match), POSIX bracket expressions, nested classes and `&&`, `\D` `\W` `\S` inside a class, and the `/x` and `/m` flags.
- The gem's license metadata lists Apache-2.0 alongside MIT: the native extension includes Nupur (`vendor/nupur`), which is under the Apache License 2.0.

### Added

- `LexerKit::InternalError`, a child of `Exception`, raised for a panic in the native extension.

### Fixed

- A long run of skipped tokens (for example, a thousand comment lines) made lexing stop silently and drop the rest of the input. The VM's step budget now restarts whenever input is consumed.
- A keyword lookup made for a skipped token gave its keyword ID to the next emitted token.
- The VM no longer returns the tokens so far when it stops abnormally. Mode stack overflow, the step and zero-progress limits, an unknown opcode and a jump outside the program raise `LexerKit::VMError` (mode stack overflow raised `RuntimeError` before).
- The native extension rejects program binaries that the VM would misread instead of failing: mode 0 other than `default`, a mode name listed twice, a mode starting outside the instructions, a `PUSH_MODE` of a mode that does not exist, and DFA byte classes or transitions out of range.
- A malformed program could commit a match that ends past the input, after which the VM panicked or emitted tokens without end. It now stops with `LexerKit::VMError`.
- Two regular expressions with the same source but different options (for example `/fo+/` and `/fo+/i`) shared one DFA.
- `\d`, `\w` and `\s` inside a character class matched the letters `d`, `w` and `s`; `[\d.]+` did not match digits. An escaped non-ASCII character (`\あ`) became one wrong byte.
- `check_conflicts` (and `lexer_kit compile --dry-run` / `--verbose`) failed on a mode with a `delimited` token, or on a literal beside a `utf8_range` token. It no longer reports a literal that a regex matches only in part, and finds overlaps with multibyte characters.
- Making a token froze the caller's input String.
- Token and mode names that are not ASCII did not survive saving and loading: they came back as different Symbols.
- A program from `CompiledProgram.from_binary` raised `FrozenError` on its first lex once frozen. It is now loaded when decoded, and `freeze` loads a program first.
- `lexer_kit compile` overwrote an input file whose name does not end in `.rb`; it now appends `.lkt1` and refuses to write over its input. `lexer_kit info` printed list positions instead of token IDs. `lexer_kit lex -f json` failed on a token that ends inside a multibyte character; `lex` now reads its input as bytes.
- Lexers with a constant longer than 65,535 bytes (for example, the trie of a few hundred literals sharing a first byte) were corrupted when saved: the length was truncated to 16 bits.
- Pushing a mode that is referenced before an earlier-defined mode entered the wrong mode. Mode IDs now follow definition order. A saved program whose mode list is out of mode ID order fails to load instead of entering the wrong mode; recompile such artifacts.
- Definitions over the limits of the instruction encoding emitted wrong tokens instead of failing: more than 1,016 tokens besides keywords, more than 1,024 distinct regular expressions or tokens in one mode, or jump targets beyond instruction 16,383. They now raise `LexerKit::CompileError`. Values that do not fit a field of the program binary raise `ArgumentError` when encoding.
- The source gem now contains the workspace's `Cargo.toml` and `Cargo.lock`, so it builds with the release profile and the locked dependency versions.

## v0.6.1

### Fixed

- Publish precompiled gems with versionless platforms (e.g. `arm64-darwin` instead of `arm64-darwin-23`) via rb-sys-dock cross-compilation, so binary gems install on any macOS / Linux version. Targets: `x86_64-linux`, `aarch64-linux`, `x86_64-darwin`, `arm64-darwin` for Ruby 3.3 / 3.4 / 4.0.
- Declare `rb_sys` as a dependency so the source gem builds without a preinstalled `rb_sys`.
- Load Ruby-version-specific precompiled binaries (`lexer_kit_rust/<ruby minor>/`), falling back to the locally compiled extension.

## v0.6.0

### Removed

- `text_block` DSL command.
- `text_block` opcode support.

## v0.5.0

### Added

- Rust native extension backend for high-throughput lexing and stream APIs.
- CLI commands for `compile`, `lex`, `info`, `disasm`, and `visualize`.
- Compiled lexer serialization via text container (`.lkt1`) and binary container (`.lkb1`).
- Rich diagnostic errors with source span rendering.
- Builder DSL features for tokens, modes, keywords, and delimited/scan_until patterns.

### Changed

- Enabled native gem packaging tasks in Rake (`rake native gem`) via `RbSys::ExtensionTask` gemspec integration.
- Compiled program binary serializer format updated to v3 with token metadata support.
- `.lkb1` container header format updated to v4 with metadata TLV support.

### Removed

- Jsonnet example files under `examples/languages` and `examples/parsers`.
- `SCAN_INDENTED_DELIM` / `ADVANCE_MATCH` opcodes and VM implementations.
