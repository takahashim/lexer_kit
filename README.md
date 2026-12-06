# LexerKit

A high-performance lexer toolkit for Ruby.
Define tokenizers with a Ruby DSL and run them through a Rust native extension.

## Features

- DSL-based lexer definition
- Fast stream lexing with minimal allocation
- On-demand token object creation for diagnostics
- Compiled lexer serialization
- Regex-based token patterns compiled to DFA

## Installation

```ruby
# Gemfile
gem "lexer_kit"
```

```bash
bundle install
```

Precompiled gems are published for x86_64 and arm64 Linux and macOS, for Ruby 3.3, 3.4 and 4.0.
On other platforms the gem builds its native extension from source, which needs Rust 1.95 or later.

## Quick Start

```ruby
require "lexer_kit"

lexer = LexerKit.build do
  token :NUMBER, /[0-9]+/
  token :PLUS,   "+"
  token :MINUS,  "-"
  token :SPACE,  /[ \t\r\n]+/, skip: true
end.compile

stream = lexer.stream("12 + 34 - 5")
until stream.eof?
  puts "#{stream.token_name}: #{stream.text.inspect}"
  stream.advance
end
```

## Core DSL

### `token`

```ruby
token :IDENT,  /[a-zA-Z_][a-zA-Z0-9_]*/
token :ARROW,  "->"
token :SPACE,  /[ \t]+/, skip: true
token :DQUOTE, '"', push: :string
token :END_Q,  '"', pop: true
```

Options:

- `skip: true` skips emitting the token
- `push: :mode_name` pushes a mode
- `pop: true` pops the current mode

### `keyword` / `define_keywords`

```ruby
token :IDENT, /[a-z_]+/
keyword :IF, "if"
define_keywords :else, :while, :return
```

### `mode`

```ruby
LexerKit.build do
  token :DQUOTE, '"', push: :string
  token :IDENT,  /[a-z]+/

  mode :string do
    token :CONTENT, /[^"\\]+/
    token :ESCAPE,  /\\./
    token :DQUOTE,  '"', pop: true
  end
end
```

### `scan_until` / `delimited`

```ruby
scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

delimited :TEXT, delimiter: "{{" do
  token :IDENT, /[a-zA-Z_]+/
  token :DOT,   "."
  token :CLOSE, "}}", pop: true
end
```

### `utf8_range`

```ruby
token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")
token :CJK,      LexerKit.utf8_range(0x4E00..0x9FFF)
```

## Regex Notes

- Most common regex syntax is supported (`[]`, quantifiers, groups, alternation, escapes, `/.../i`)
- Unsupported syntax raises `LexerKit::ParseError`: lookaround, backreferences, anchors (`^`, `$`, `\A`, `\z`), `\B`, POSIX classes, and flags other than `/i`
- `.` and negated classes match one byte; use `utf8_range` for multibyte characters
- `*?`, `+?`, `??` are parsed but behave as longest-match (DFA behavior)

## Stream API and Error Handling

`stream.start` and `stream.len` are byte offsets.

```ruby
stream = lexer.stream(input)
until stream.eof?
  if stream.error?
    token = stream.make_token
    puts token.render_diagnostic("unexpected character")
  end
  stream.advance
end
```

`LexerKit` always falls back to `:INVALID` for unmatched input.

## Serialization

Pre-compile lexers for faster startup:

```ruby
lexer = builder.compile
LexerKit::Format::LKT1.save(lexer, path: "lexer.lkt1")
LexerKit::Format::LKB1.save(lexer, path: "lexer.lkb1")
```

```bash
lexer_kit compile lexer.rb -o lexer.lkt1
```

Load later:

```ruby
lexer = LexerKit.load_lexer(File.expand_path("data/lexer.lkt1", __dir__))
```

## Performance Snapshot

JSON benchmark (600KB input, project benchmark script):

- LexerKit: `95.2 i/s`
- StringScanner: `4.8 i/s` (about `20x` slower)

## License

MIT License.
The native extension includes Nupur from [Makiri](https://github.com/takahashim/makiri) in `vendor/nupur`, under the Apache License 2.0 (`vendor/nupur/LICENSE`, `vendor/nupur/NOTICE`).
