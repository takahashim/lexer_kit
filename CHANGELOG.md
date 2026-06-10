# Changelog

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
