#!/usr/bin/env ruby
# frozen_string_literal: true

# API Comparison benchmark for LexerKit
# Compares stream, tokenize, and lex_native APIs

require "bundler/setup"
require "lexer_kit"
require "benchmark"

# Test data generator
def generate_json(size)
  items = (0...size).map do |i|
    %("key#{i}": #{i}, "str#{i}": "value#{i}", "bool#{i}": #{i.even?})
  end
  "{\n  #{items.join(",\n  ")}\n}"
end

# Build JSON lexer
JSON_LEXER = LexerKit.build do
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

SIZE = 10_000
ITERATIONS = 10
WARMUP = 3

input = generate_json(SIZE)
input_kb = input.bytesize / 1024.0

puts "=" * 60
puts "LexerKit API Comparison"
puts "=" * 60
puts
puts "Input: JSON #{SIZE} items (#{format('%.1f', input_kb)} KB)"
puts

# Count tokens for reference
stream = JSON_LEXER.stream(input)
token_count = 0
until stream.eof?
  stream.advance
  token_count += 1
end
puts "Token count: #{token_count}"
puts

# ============================================================================
# Speed Comparison
# ============================================================================
puts "-" * 60
puts "Speed Comparison"
puts "-" * 60

# Warmup
WARMUP.times do
  s = JSON_LEXER.stream(input)
  s.advance until s.eof?

  JSON_LEXER.tokenize(input)
  JSON_LEXER.lowlevel_each(input) { |_t, _s, _l| } # rubocop:disable Lint/EmptyBlock
end

# Benchmark stream
stream_time = Benchmark.realtime do
  ITERATIONS.times do
    s = JSON_LEXER.stream(input)
    s.advance until s.eof?
  end
end

# Benchmark tokenize
tokenize_time = Benchmark.realtime do
  ITERATIONS.times do
    JSON_LEXER.tokenize(input)
  end
end

# Benchmark lowlevel_each
lowlevel_each_time = Benchmark.realtime do
  ITERATIONS.times do
    JSON_LEXER.lowlevel_each(input) { |_tok, _start, _len| } # rubocop:disable Lint/EmptyBlock
  end
end

stream_avg = stream_time / ITERATIONS
tokenize_avg = tokenize_time / ITERATIONS
lowlevel_each_avg = lowlevel_each_time / ITERATIONS

fastest = [stream_avg, tokenize_avg, lowlevel_each_avg].min

puts
puts "  stream:     #{format('%.3f', stream_avg * 1000)} ms (#{format('%.2f', fastest / stream_avg)}x)"
puts "  tokenize:   #{format('%.3f', tokenize_avg * 1000)} ms (#{format('%.2f', fastest / tokenize_avg)}x)"
puts "  lowlevel_each: #{format('%.3f', lowlevel_each_avg * 1000)} ms (#{format('%.2f', fastest / lowlevel_each_avg)}x)"

# ============================================================================
# Memory Comparison
# ============================================================================
puts
puts "-" * 60
puts "Memory Comparison (objects allocated per call)"
puts "-" * 60

# stream API
GC.start
before = GC.stat[:total_allocated_objects]
100.times do
  s = JSON_LEXER.stream(input)
  s.advance until s.eof?
end
GC.start
after = GC.stat[:total_allocated_objects]
stream_alloc = (after - before) / 100

# tokenize API
GC.start
before = GC.stat[:total_allocated_objects]
100.times do
  JSON_LEXER.tokenize(input)
end
GC.start
after = GC.stat[:total_allocated_objects]
tokenize_alloc = (after - before) / 100

# lowlevel_each API
GC.start
before = GC.stat[:total_allocated_objects]
100.times do
  JSON_LEXER.lowlevel_each(input) { |_tok, _start, _len| } # rubocop:disable Lint/EmptyBlock
end
GC.start
after = GC.stat[:total_allocated_objects]
lowlevel_each_alloc = (after - before) / 100

puts
puts "  stream:     #{stream_alloc} objects"
puts "  tokenize:   #{tokenize_alloc} objects"
puts "  lowlevel_each: #{lowlevel_each_alloc} objects"

# ============================================================================
# Recommendation
# ============================================================================
puts
puts "-" * 60
puts "API Selection Guide"
puts "-" * 60
puts
puts "  stream:     Best for parser integration, lazy evaluation"
puts "              Lowest memory, returns Token objects"
puts
puts "  tokenize:   Best for simple batch processing"
puts "              Returns array of Token objects"
puts
puts "  lowlevel_each: Best for maximum speed with custom processing"
puts "              Callback-based, returns raw token IDs"
puts
puts "=" * 60
