#!/usr/bin/env ruby
# frozen_string_literal: true

# Benchmark: lowlevel_each (callback) vs stream (streaming)
#
# Compares the performance of the callback-based API vs the stream-based API.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))

require "benchmark/ips"
require "lexer_kit"

# =============================================================================
# Build JSON Lexer
# =============================================================================
def build_json_lexer
  LexerKit.build do
    token :WHITESPACE, /[ \t\r\n]+/, skip: true
    token :LBRACE,   "{"
    token :RBRACE,   "}"
    token :LBRACKET, "["
    token :RBRACKET, "]"
    token :COLON,    ":"
    token :COMMA,    ","
    token :STRING,   /"(?:[^"\\]|\\.)*"/
    token :NUMBER,   /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/
    token :TRUE,     "true"
    token :FALSE,    "false"
    token :NULL,     "null"
    error :INVALID
  end.compile
end

# =============================================================================
# Generate Test Data
# =============================================================================
def generate_json_data(num_users)
  users = (1..num_users).map do |i|
    %({"id": #{i}, "name": "User #{i}", "email": "user#{i}@example.com", "active": #{i.even?}, "score": #{(i * 1.5) % 100}})
  end
  "[#{users.join(',')}]"
end

def format_number(n)
  n.to_i.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

# =============================================================================
# Main
# =============================================================================
puts
puts "Stream Benchmark: lowlevel_each (callback) vs stream (streaming)"
puts "=" * 60
puts

# Generate test data
num_users = 500
input = generate_json_data(num_users)
puts "Input size: #{(input.bytesize / 1024.0).round(1)} KB"

# Build lexer
lexer = build_json_lexer
puts "C extension: #{lexer.native? ? 'loaded' : 'not available'}"

# Count tokens
stream = lexer.stream(input)
token_count = 0
until stream.eof?
  token_count += 1
  stream.advance
end
puts "Total tokens: #{format_number(token_count)}"
puts

unless lexer.native?
  puts "ERROR: C extension not loaded."
  exit 1
end

# =============================================================================
# Benchmark: Minimal Iteration
# =============================================================================
puts "Benchmark: Minimal iteration"
puts "-" * 60

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  x.report("lowlevel_each (callback)") do
    lexer.lowlevel_each(input) { |tok, start, len| }
  end

  x.report("stream (streaming)") do
    s = lexer.stream(input)
    until s.eof?
      s.advance
    end
  end

  x.compare!
end

puts
puts "=" * 60
puts "Benchmark: Parser-like iteration"
puts "-" * 60
puts
puts "This simulates a parser that reads token id and spans"
puts

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  x.report("lowlevel_each (callback)") do
    sum = 0
    lexer.lowlevel_each(input) { |tok, start, len| sum += tok + start + len }
    sum
  end

  x.report("stream (streaming)") do
    s = lexer.stream(input)
    sum = 0
    until s.eof?
      sum += s.token_id + s.start + s.len
      s.advance
    end
    sum
  end

  x.compare!
end

puts
puts "=" * 60
puts "Benchmark: Stream with lookahead"
puts "-" * 60
puts
puts "This tests the lookahead capability of stream"
puts

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  x.report("stream + peek(1)") do
    s = lexer.stream(input)
    until s.eof?
      s.token_id
      s.peek_token_id(1)
      s.advance
    end
  end

  x.report("stream + peek(3)") do
    s = lexer.stream(input)
    until s.eof?
      s.token_id
      s.peek_token_id(1)
      s.peek_token_id(2)
      s.peek_token_id(3)
      s.advance
    end
  end

  x.compare!
end

puts
puts "=" * 60
puts "Notes"
puts "-" * 60
puts
puts "Minimal iteration compares raw iteration overhead."
puts "Parser-like iteration simulates reading token id and spans."
puts "lowlevel_each (callback) uses rb_yield_values for each token."
puts "stream uses lkt_lex_collect which lexes all tokens into a C array first,"
puts "then provides stream access with O(1) lookahead."
puts
