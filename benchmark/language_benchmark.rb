#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "benchmark/ips"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "lexer_kit"

# ECMAScript Lexer (ES2020)
# Based on examples/languages/ecmascript.rb
ecmascript_dsl = lambda {
  LexerKit.build do
    # Comments
    token :HASHBANG, /\#![^\n]*/
    token :LINE_COMMENT, %r{//[^\n]*}
    token :BLOCK_COMMENT, %r{/\*[^*]*\*+([^/*][^*]*\*+)*/}

    # Whitespace
    token :WHITESPACE, /[\t\v\f \u00A0\uFEFF]+/, skip: true
    token :LINE_TERMINATOR, /\r?\n|\r/

    # String Literals
    token :STRING_DOUBLE, /"(?:[^"\\]|\\.)*"/
    token :STRING_SINGLE, /'(?:[^'\\]|\\.)*'/
    token :TEMPLATE_LITERAL, /`(?:[^`\\]|\\.)*`/

    # Numeric Literals (BigInt must come before regular)
    token :BIGINT_HEX, /0[xX][0-9a-fA-F]([0-9a-fA-F_]*[0-9a-fA-F])?n/
    token :BIGINT_OCT, /0[oO][0-7]([0-7_]*[0-7])?n/
    token :BIGINT_BIN, /0[bB][01]([01_]*[01])?n/
    token :BIGINT_DEC, /[0-9]([0-9_]*[0-9])?n/
    token :NUMBER_FLOAT, /([0-9]([0-9_]*[0-9])?\.[0-9]?([0-9_]*[0-9])?|\.[0-9]([0-9_]*[0-9])?)([eE][+-]?[0-9]([0-9_]*[0-9])?)?|[0-9]([0-9_]*[0-9])?[eE][+-]?[0-9]([0-9_]*[0-9])?/
    token :NUMBER_HEX, /0[xX][0-9a-fA-F]([0-9a-fA-F_]*[0-9a-fA-F])?/
    token :NUMBER_OCT, /0[oO][0-7]([0-7_]*[0-7])?/
    token :NUMBER_BIN, /0[bB][01]([01_]*[01])?/
    token :NUMBER_DEC, /[0-9]([0-9_]*[0-9])?/

    # Identifiers
    token :PRIVATE_IDENTIFIER, /#[a-zA-Z_$][a-zA-Z0-9_$]*/
    token :IDENTIFIER, /[a-zA-Z_$][a-zA-Z0-9_$]*/

    # Keywords (ES2020)
    define_keywords :await, :break, :case, :catch, :class, :const, :continue
    define_keywords :debugger, :default, :delete, :do, :else, :enum, :export
    define_keywords :extends, :false, :finally, :for, :function, :if, :import
    define_keywords :in, :instanceof, :let, :new, :null, :return, :super
    define_keywords :switch, :this, :throw, :true, :try, :typeof, :undefined
    define_keywords :var, :void, :while, :with, :yield
    define_keywords :implements, :interface, :package, :private, :protected
    define_keywords :public, :static

    # Punctuators (longest first)
    token :UNSIGNED_RIGHT_SHIFT_ASSIGN, ">>>="
    token :STRICT_EQUALS, "==="
    token :STRICT_NOT_EQUALS, "!=="
    token :UNSIGNED_RIGHT_SHIFT, ">>>"
    token :EXPONENT_ASSIGN, "**="
    token :LOGICAL_AND_ASSIGN, "&&="
    token :LOGICAL_OR_ASSIGN, "||="
    token :NULLISH_ASSIGN, "??="
    token :SPREAD, "..."
    token :OPTIONAL_CHAIN, "?."

    token :EQUALS, "=="
    token :NOT_EQUALS, "!="
    token :LESS_THAN_EQUALS, "<="
    token :GREATER_THAN_EQUALS, ">="
    token :EXPONENT, "**"
    token :INCREMENT, "++"
    token :DECREMENT, "--"
    token :LEFT_SHIFT, "<<"
    token :RIGHT_SHIFT, ">>"
    token :LOGICAL_AND, "&&"
    token :LOGICAL_OR, "||"
    token :NULLISH_COALESCE, "??"
    token :ARROW, "=>"
    token :ADD_ASSIGN, "+="
    token :SUB_ASSIGN, "-="
    token :MUL_ASSIGN, "*="
    token :DIV_ASSIGN, "/="
    token :MOD_ASSIGN, "%="
    token :LEFT_SHIFT_ASSIGN, "<<="
    token :RIGHT_SHIFT_ASSIGN, ">>="
    token :BITWISE_AND_ASSIGN, "&="
    token :BITWISE_OR_ASSIGN, "|="
    token :BITWISE_XOR_ASSIGN, "^="

    token :LEFT_BRACE, "{"
    token :RIGHT_BRACE, "}"
    token :LEFT_PAREN, "("
    token :RIGHT_PAREN, ")"
    token :LEFT_BRACKET, "["
    token :RIGHT_BRACKET, "]"
    token :DOT, "."
    token :SEMICOLON, ";"
    token :COMMA, ","
    token :LESS_THAN, "<"
    token :GREATER_THAN, ">"
    token :PLUS, "+"
    token :MINUS, "-"
    token :ASTERISK, "*"
    token :SLASH, "/"
    token :PERCENT, "%"
    token :AMPERSAND, "&"
    token :PIPE, "|"
    token :CARET, "^"
    token :TILDE, "~"
    token :EXCLAMATION, "!"
    token :QUESTION, "?"
    token :COLON, ":"
    token :ASSIGN, "="
    token :AT, "@"

    error :INVALID
  end.compile
}

# Sample JavaScript code for lexing benchmark
SAMPLE_JS = <<~'JAVASCRIPT'
  #!/usr/bin/env node
  // ES2020 Feature Demo

  /* Block comment
     spanning multiple lines */

  import { readFile } from 'fs/promises';
  export default class Counter {
    #count = 0;  // Private field

    constructor(initial = 0) {
      this.#count = initial;
    }

    get value() { return this.#count; }

    increment() {
      this.#count++;
      return this;
    }

    static create(n) {
      return new Counter(n);
    }
  }

  // Numeric literals
  const decimal = 1_000_000;
  const hex = 0xFF_FF;
  const octal = 0o755;
  const binary = 0b1010_1010;
  const bigInt = 9007199254740991n;
  const float = 3.14159e-10;

  // Operators
  const a = 2 ** 10;
  const b = null ?? 'default';
  const c = obj?.prop?.value;
  const d = [...array];

  // Arrow function
  const add = (x, y) => x + y;

  // Template literal
  const msg = `Hello, world!`;

  // Async/await
  async function fetchData(url) {
    try {
      const response = await fetch(url);
      return response.json();
    } catch (err) {
      console.error(err);
    } finally {
      console.log('done');
    }
  }

  // Division (not regex!)
  const ratio = width / height / scale;
JAVASCRIPT

puts "=== ECMAScript Lexer Benchmark ==="
puts

# Build lexer once for info
lexer = ecmascript_dsl.call
blob = lexer.to_binary

puts "ECMAScript Lexer (ES2020):"
puts "  Token types: #{lexer.tokens.size}"
puts "  Blob size: #{blob.bytesize} bytes"
puts

# =============================================================================
# Compile vs Load Benchmark
# =============================================================================
puts "Benchmark: Compile vs Load from binary"
puts "-" * 60

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  x.report("Compile (DSL)") do
    ecmascript_dsl.call
  end

  x.report("Load (binary)") do
    LexerKit::IR::CompiledProgram.from_binary(blob).load_native!
  end

  x.compare!
end

puts
puts "Benchmark: Lexing (ECMAScript sample)"
puts "-" * 60
puts
puts "Input size: #{(SAMPLE_JS.bytesize / 1024.0).round(1)} KB"
puts

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  if lexer.native?
    x.report("lowlevel_each") do
      count = 0
      lexer.lowlevel_each(SAMPLE_JS) { |_, _, _| count += 1 }
      count
    end

    x.report("stream") do
      s = lexer.stream(SAMPLE_JS)
      count = 0
      until s.eof?
        count += 1
        s.advance
      end
      count
    end
  end

  x.report("tokenize") do
    lexer.tokenize(SAMPLE_JS).length
  end

  x.compare!
end
