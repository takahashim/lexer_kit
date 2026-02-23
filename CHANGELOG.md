# Changelog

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

- `text_block` DSL (calling it now raises `BuildError` with migration guidance to `scan_until` or `delimited + mode`).
- Jsonnet example files under `examples/languages` and `examples/parsers`.
- Compiler emission for `SCAN_INDENTED_DELIM` / `ADVANCE_MATCH` (runtime opcode support is retained for old binary compatibility).
