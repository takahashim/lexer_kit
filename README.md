# LexerKit

A high-performance lexer toolkit for Ruby.
Define tokenizers using a simple DSL and achieve fast lexical analysis with a Rust native extension.

## Features

- Simple DSL: Define lexers with an intuitive Ruby DSL
- High Performance: Native execution via Rust extension
- Minimal Allocation: Stream API avoids Ruby token objects; token objects are created on-demand when needed
- Serialization: Save and load compiled lexers to/from files
- Regex Support: Regular expression patterns are automatically compiled to DFAs

## Installation

```ruby
# Gemfile
gem 'lexer_kit'
```

```bash
bundle install
```

## Basic Usage

```ruby
require 'lexer_kit'

# Define a lexer
builder = LexerKit.build do
  token :NUMBER,     /[0-9]+/
  token :PLUS,       "+"
  token :MINUS,      "-"
  token :STAR,       "*"
  token :SLASH,      "/"
  token :LPAREN,     "("
  token :RPAREN,     ")"
  token :WHITESPACE, /[ \t\n]+/, skip: true
end

# Compile
lexer = builder.compile

# Execute lexing (stream)
input = "12 + 34 * (56 - 78)"

stream = lexer.stream(input)
until stream.eof?
  name = stream.token_name
  text = stream.text
  puts "#{name}: #{text.inspect}"
  stream.advance
end
```

Output:
```
NUMBER: "12"
PLUS: "+"
NUMBER: "34"
STAR: "*"
LPAREN: "("
NUMBER: "56"
MINUS: "-"
NUMBER: "78"
RPAREN: ")"
```

## DSL Reference

### token - Token Definition

```ruby
token :TOKEN_NAME, pattern, options
```

#### Patterns

- String: Matches a fixed string
- Regexp: Matches a regular expression pattern (compiled to DFA)

```ruby
# Fixed strings
token :ARROW,    "->"
token :LBRACE,   "{"

# Regular expressions
token :IDENT,    /[a-zA-Z_][a-zA-Z0-9_]*/
token :NUMBER,   /[0-9]+(\.[0-9]+)?/
token :STRING,   /"[^"]*"/
```

#### Supported Regex Syntax

| Syntax | Description | Example |
|--------|-------------|---------|
| Literal | Matches exact characters | `abc` |
| `.` | Any character except newline | `a.c` |
| `[abc]` | Character class (any one) | `[aeiou]` |
| `[a-z]` | Range | `[0-9A-Fa-f]` |
| `[^abc]` | Negated character class | `[^"\\]` |
| `\d` `\D` | Digit / Non-digit | `\d+` |
| `\w` `\W` | Word char / Non-word char | `\w+` |
| `\s` `\S` | Whitespace / Non-whitespace | `\s*` |
| `\n` `\r` `\t` | Newline, carriage return, tab | `\r?\n` |
| `*` | Zero or more | `a*` |
| `+` | One or more | `a+` |
| `?` | Zero or one | `a?` |
| `{n}` `{n,}` `{n,m}` | Repetition count | `a{2,4}` |
| `\|` | Alternation | `cat\|dog` |
| `(...)` | Grouping | `(ab)+` |
| `(?:...)` | Non-capturing group | `(?:ab)+` |
| `\\` | Escape | `\.` `\\` |
| `\xHH` | Hex escape | `\x41` (= "A") |
| `\uHHHH` | Unicode escape | `\u3042` (= "あ") |
| `/pattern/i` | Case-insensitive | `/select/i` |

#### Unsupported Regex Features

LexerKit compiles regex to DFA (Deterministic Finite Automaton), so features that require backtracking are not supported:

| Feature | Reason |
|---------|--------|
| `^` `$` `\A` `\z` | Anchors - lexers always match from current position |
| `\b` `\B` | Word boundaries - requires context awareness |
| `(?=...)` `(?!...)` | Lookahead - requires backtracking |
| `(?<=...)` `(?<!...)` | Lookbehind - requires backtracking |
| `\1` `\2` | Backreferences - requires backtracking |
| `*?` `+?` `??` | Non-greedy quantifiers - DFA always matches longest |
| `(?i)` | Inline flags - use `/pattern/i` instead |
| `\p{L}` `\P{L}` | Unicode properties |
| `[[:alpha:]]` | POSIX character classes |
| `(?P<name>...)` | Named capture groups |

**Note**: Non-greedy quantifiers (`*?`, `+?`) are parsed but behave the same as greedy quantifiers because DFA always performs longest-match.

#### Options

| Option | Type | Description |
|--------|------|-------------|
| `skip` | Boolean | If `true`, skip without emitting token |
| `push` | Symbol | Push specified mode onto stack after match |
| `pop` | Boolean | If `true`, pop mode from stack after match |

```ruby
# Skip (whitespace and comments)
token :WHITESPACE, /[ \t]+/, skip: true
token :COMMENT,    /#[^\n]*/, skip: true

# Mode switching
token :DQUOTE, '"', push: :string_mode
```

### error - Error Token (Deprecated)

`error` DSL is deprecated. LexerKit always uses `:INVALID` as the fallback token.

```ruby
# Deprecated: warning is shown, argument is ignored
error :UNMATCHED_CHAR
```

Unmatched input is recovered one byte at a time as `:INVALID`.

### keyword - Keyword Definition

Use to distinguish keywords from identifier tokens.

```ruby
# Individual definition
keyword :IF,    "if"
keyword :ELSE,  "else"
keyword :WHILE, "while"

# Bulk definition (creates uppercase token names from lowercase symbols)
define_keywords :if, :else, :while, :for, :return
# => keyword(:IF, "if"), keyword(:ELSE, "else"), ...
```

### mode - Mode Definition

Define modes for context-sensitive lexing.

```ruby
LexerKit.build do
  # Default mode
  token :DQUOTE, '"', push: :string
  token :IDENT,  /[a-z]+/

  # String mode
  mode :string do
    token :STRING_CONTENT, /[^"\\]+/
    token :ESCAPE,         /\\./
    token :DQUOTE,         '"', pop: true
  end
end
```

### scan_until - Block Comments and Similar

Scan text until a closing delimiter. Ideal for block comments.

```ruby
LexerKit.build do
  # Block comment /* ... */
  scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

  token :LINE_COMMENT, %r{//[^\n]*}, skip: true
  token :IDENT, /[a-z]+/
end
```

### delimited - Delimited Text (for templates)

Process text delimited by markers, like template engines.

```ruby
LexerKit.build do
  delimited :TEXT, delimiter: "{{" do
    token :IDENT, /[a-zA-Z_]+/
    token :DOT,   "."
    token :CLOSE, "}}", pop: true
  end
end
```

### utf8_range - Unicode Character Ranges

Helper for matching Unicode character ranges (e.g., Japanese, CJK).

```ruby
LexerKit.build do
  # Hiragana
  token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")

  # CJK characters (by codepoint)
  token :CJK, LexerKit.utf8_range(0x4E00..0x9FFF)

  # Multiple ranges
  token :JP_CHAR, LexerKit.utf8_range("ぁ".."ん", "ァ".."ヶ")

end
```

### version - Version Setting

Set a version number for serialization.

```ruby
LexerKit.build do
  version 2  # Custom version number
  # ...
end
```

## Working with Compiled Lexers

### Token Information

```ruby
lexer = builder.compile

# List token names
lexer.tokens        # => [:NUMBER, :PLUS, :MINUS, ...]

# ID to name
lexer.token_name(8) # => :NUMBER  (user-defined tokens start at 8)

# Name to ID
lexer.token_id(:PLUS) # => 9

# Version
lexer.version       # => 1
```

### Lexing

```ruby
# Stream (recommended)
stream = lexer.stream(input)
until stream.eof?
  token_id = stream.token_id
  start = stream.start
  length = stream.len
  stream.advance
end
```

Important: `start` and `length` are byte positions. Be careful with multi-byte characters.

```ruby
input = "variable = 123"
stream = lexer.stream(input)
until stream.eof?
  text = stream.text
  # stream.text is byteslice-equivalent
  stream.advance
end
```

### On-Demand Token API

For error handling with zero overhead in the normal case:

```ruby
stream = lexer.stream(input)
until stream.eof?
  if stream.error?
    # Only create Token object when needed
    token = stream.make_token
    puts token.render_diagnostic("unexpected character")
  end
  stream.advance
end
```

The on-demand API provides:

```ruby
# Check if current token is an error token (fast)
stream.error? # => true/false

# Create a Token object on demand (only when needed)
token = stream.make_token
token.id       # Integer
token.name     # :WORD, :NUMBER, etc.
token.text     # String
token.start    # Byte offset
token.len      # Length
token.line     # Line number (1-based)
token.col      # Column number (1-based)
token.error?   # Is this an error token?
```

This approach has near-zero overhead when there are no errors, as Token objects are only created on demand.

## Serialization

Save compiled lexers to `.lkt1` files for fast startup.

### Saving Compiled Lexers

```ruby
# Compile and save
lexer = builder.compile
LexerKit::Format::LKT1.save(lexer, path: "lexer.lkt1")
LexerKit::Format::LKB1.save(lexer, path: "lexer.lkb1")
```

Or use the CLI:

```bash
lexer_kit compile lexer.rb
# => lexer.lkt1

lexer_kit compile lexer.rb -o output.lkt1
# => output.lkt1
```

### Loading Compiled Lexers

```ruby
# Load from relative path (from current directory)
lexer = LexerKit.load_lexer("lexers/lexer.lkt1")

# Load from absolute path
lexer = LexerKit.load_lexer("/path/to/lexer.lkt1")

# Load relative to file location (recommended for gems/libraries)
lexer = LexerKit.load_lexer(File.expand_path("../data/lexer.lkt1", __dir__))
```

### Recommended Pattern

```ruby
# lib/my_language/lexer.rb
module MyLanguage
  def self.lexer
    # Load from lib/my_language/data/lexer.lkt1
    @lexer ||= LexerKit.load_lexer(File.expand_path("data/lexer.lkt1", __dir__))
  end
end
```

Pre-compile during build/release:

```bash
lexer_kit compile lib/my_language/lexer_dsl.rb -o lib/my_language/data/lexer.lkt1
```

## Tutorials

### Example: JSON Lexer

JSON has a simple structure, ideal for learning lexer basics.

#### JSON Syntax Elements

```json
{
  "name": "Alice",
  "age": 30,
  "active": true,
  "scores": [85, 92, 78],
  "address": null
}
```

JSON tokens:

| Type | Tokens |
|------|--------|
| Structural | `{` `}` `[` `]` `:` `,` |
| Literals | `true` `false` `null` |
| String | `"..."` |
| Number | `123` `-45.67` `1.2e10` |
| Whitespace | Space, tab, newline (skip) |

#### Lexer Definition

```ruby
require 'lexer_kit'

json_lexer = LexerKit.build do
  # Structural symbols
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :COLON,    ":"
  token :COMMA,    ","

  # Literal keywords
  token :TRUE,  "true"
  token :FALSE, "false"
  token :NULL,  "null"

  # String: double-quoted with escape sequences
  token :STRING, /"(?:[^"\\]|\\.)*"/

  # Number: integer, decimal, exponential
  token :NUMBER, /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/

  # Whitespace: skip
  token :WHITESPACE, /[ \t\r\n]+/, skip: true

  # Error token
end.compile
```

#### Execution

```ruby
input = '{"name": "Alice", "age": 30, "active": true}'

puts "Token list:"
stream = json_lexer.stream(input)
until stream.eof?
  name = stream.token_name
  text = stream.text
  puts "  #{name.to_s.ljust(10)} #{text.inspect}"
  stream.advance
end
```

Output:

```
Token list:
  LBRACE     "{"
  STRING     "\"name\""
  COLON      ":"
  STRING     "\"Alice\""
  COMMA      ","
  STRING     "\"age\""
  COLON      ":"
  NUMBER     "30"
  COMMA      ","
  STRING     "\"active\""
  COLON      ":"
  TRUE       "true"
  RBRACE     "}"
```

---

### Saving and Loading Lexers

Compile to `.lkt1` to reduce startup time:

```bash
lexer_kit compile json_lexer.rb
# => json_lexer.lkt1
```

Then load with `LexerKit.load_lexer`. See [Serialization](#serialization) for details.

## Performance

### Benchmark

JSON lexer benchmark results (10MB, ~2.6 million tokens):

```
$ bundle exec ruby benchmark/json_lexer_benchmark.rb

Comparison:
        LexerKit (Rust):     4.0 i/s
       StringScanner:        0.5 i/s - 8.77x  slower
```

The Rust extension is approximately 8.8x faster than StringScanner.

### Compile Time vs .lkt1 Loading

For CLI tools that start frequently, compile time matters. Loading from `.lkt1` files is significantly faster:

| Lexer       | Tokens | Compile  | Load    | Speedup |
|-------------|--------|----------|---------|---------|
| JSON        | 13     | 50ms     | 0.2ms   | 222x    |
| ECMAScript  | 126    | 290ms    | 1.2ms   | 233x    |

Loading .lkt1 is 100-200x faster than compiling from DSL.

#### Recommended Pattern for CLI Tools

Pre-compile `.lkt1` files during build:

```bash
lexer_kit compile my_lexer.rb -o lib/my_app/data/lexer.lkt1
```

See [Serialization](#serialization) for loading patterns.

### Best Practices

1. Token definition order: Define longer patterns first (`->` before `-`)
2. Skip tokens: Use `skip: true` for unnecessary tokens (whitespace, comments)
3. Reuse lexers: Reuse the same lexer instance
4. Byte slicing: Use `input.byteslice(start, length)` instead of `input[start, length]`

## Architecture

```
+-----------------------------------------+
|             Ruby DSL                    |
|  (token, keyword, mode, error defs)     |
+-----------------------------------------+
                    |
                    v compile
+-----------------------------------------+
|          CompiledProgram                |
|  +----------+----------+------------+   |
|  | Instrs   | DFA Table| Const Pool |   |
|  |  (IR)    |(byte cls)| (literals) |   |
|  +----------+----------+------------+   |
+-----------------------------------------+
                    |
                    v lex
+-----------------------------------------+
|         VM (Rust native extension)      |
|  - Instruction execution loop           |
|  - DFA transitions                      |
|  - yield (token_id, start, length)      |
+-----------------------------------------+
```

## License

MIT License
