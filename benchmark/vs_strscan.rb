#!/usr/bin/env ruby
# frozen_string_literal: true

# LexerKit vs StringScanner comparison benchmark
# Uses benchmark-ips for statistically significant results

require "bundler/setup"
require "benchmark/ips"
require "strscan"
require "lexer_kit"

# =============================================================================
# StringScanner-based JSON Lexer (Baseline)
# =============================================================================
class StringScannerJsonLexer
  TOKENS = {
    /\{/ => :LBRACE,
    /\}/ => :RBRACE,
    /\[/ => :LBRACKET,
    /\]/ => :RBRACKET,
    /:/ => :COLON,
    /,/ => :COMMA,
    /"(?:[^"\\]|\\.)*"/ => :STRING,
    /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/ => :NUMBER,
    /true/ => :TRUE,
    /false/ => :FALSE,
    /null/ => :NULL,
    /[ \t\r\n]+/ => :WHITESPACE
  }.freeze

  def initialize(source)
    @scanner = StringScanner.new(source)
  end

  def tokenize
    tokens = []
    until @scanner.eos?
      matched = false
      TOKENS.each do |pattern, type|
        if @scanner.scan(pattern)
          tokens << [type, @scanner.matched] unless type == :WHITESPACE
          matched = true
          break
        end
      end
      unless matched
        char = @scanner.getch
        tokens << [:ERROR, char]
      end
    end
    tokens
  end
end

# =============================================================================
# LexerKit JSON Lexer
# =============================================================================
LEXER_KIT_JSON = LexerKit.build do
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :COLON,    ":"
  token :COMMA,    ","
  token :TRUE,     "true"
  token :FALSE,    "false"
  token :NULL,     "null"
  token :STRING,   /"(?:[^"\\]|\\.)*"/
  token :NUMBER,   /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/
  token :WHITESPACE, /[ \t\r\n]+/, skip: true
  error :INVALID
end.compile

# =============================================================================
# Test Data
# =============================================================================
def generate_json(size)
  items = (0...size).map do |i|
    %("key#{i}": #{i}, "str#{i}": "value#{i}", "bool#{i}": #{i.even?})
  end
  "{\n  #{items.join(",\n  ")}\n}"
end

# =============================================================================
# Benchmarks
# =============================================================================
SIZES = [100, 1_000, 10_000]

puts "=" * 60
puts "LexerKit vs StringScanner"
puts "=" * 60

SIZES.each do |size|
  input = generate_json(size)
  input_kb = input.bytesize / 1024.0

  puts
  puts "-" * 60
  puts "JSON: #{size} items (#{format('%.1f', input_kb)} KB)"
  puts "-" * 60

  Benchmark.ips do |x|
    x.config(warmup: 2, time: 5)

    x.report("LexerKit (stream)") do
      stream = LEXER_KIT_JSON.stream(input)
      stream.advance until stream.eof?
    end

    x.report("StringScanner") do
      StringScannerJsonLexer.new(input).tokenize
    end

    x.compare!
  end
end

puts
puts "=" * 60
puts "Done"
puts "=" * 60
