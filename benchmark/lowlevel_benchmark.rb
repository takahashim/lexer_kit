#!/usr/bin/env ruby
# frozen_string_literal: true

# Benchmark: lowlevel_each vs on-demand Token API
#
# Compares performance of the fast lowlevel_each API vs the on-demand Token API.

require "bundler/setup"
require "benchmark/ips"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "lexer_kit"

# Build JSON lexer
json_lexer = LexerKit.build do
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

# Sample JSON data
sample_json = <<~JSON
  {
    "users": [
      {"id": 1, "name": "Alice", "email": "alice@example.com", "active": true},
      {"id": 2, "name": "Bob", "email": "bob@example.com", "active": false},
      {"id": 3, "name": "Charlie", "email": "charlie@example.com", "active": true}
    ],
    "metadata": {
      "total": 3,
      "page": 1,
      "perPage": 10
    }
  }
JSON

# Generate larger input
large_json = sample_json * 1000
puts "=== lowlevel_each vs on-demand Token API Benchmark ==="
puts
puts "Input size: #{(large_json.bytesize / 1024.0).round(1)} KB"

# Count tokens
token_count = 0
json_lexer.lowlevel_each(large_json) { |_, _, _| token_count += 1 }
puts "Token count: #{token_count}"
puts

puts "Running benchmark..."
puts "-" * 60

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  x.report("lowlevel_each (baseline)") do
    json_lexer.lowlevel_each(large_json) { |_, _, _| }
  end

  x.report("lowlevel_each + error_token?") do
    json_lexer.lowlevel_each(large_json) do |tok, start, len|
      json_lexer.error_token?(tok)
    end
  end

  x.report("lowlevel_each + error_token? + token_name") do
    json_lexer.lowlevel_each(large_json) do |tok, start, len|
      if json_lexer.error_token?(tok)
        json_lexer.make_token(tok, start, len, input: large_json)
      else
        json_lexer.token_name(tok)
      end
    end
  end

  x.compare!
end

puts
puts "Summary:"
puts "  - lowlevel_each is the fastest option for performance-critical code"
puts "  - lowlevel_each + error_token? adds minimal overhead"
puts "  - Use lowlevel_each + error_token? + make_token for best performance with error handling"
puts
puts "Recommendation:"
puts "  - Use lowlevel_each for raw token stream processing"
puts "  - Use error_token? and make_token for on-demand Token objects"
