#!/usr/bin/env ruby
# frozen_string_literal: true

# Throughput benchmark for LexerKit
# Measures MB/s and tokens/s for various language lexers

require "bundler/setup"
require "lexer_kit"
require "benchmark"

# Test data generators
module TestData
  def self.json(size)
    items = (0...size).map do |i|
      %("key#{i}": #{i}, "str#{i}": "value#{i}", "bool#{i}": #{i.even?})
    end
    "{\n  #{items.join(",\n  ")}\n}"
  end

  def self.javascript(size)
    lines = (0...size).map do |i|
      case i % 5
      when 0
        "const x#{i} = #{i};"
      when 1
        "let y#{i} = \"string#{i}\";"
      when 2
        "function fn#{i}(a, b) { return a + b; }"
      when 3
        "// comment #{i}"
      when 4
        "if (x#{i} > 0) { console.log(x#{i}); }"
      end
    end
    lines.join("\n")
  end
end

def format_throughput(bytes, seconds)
  mb_per_sec = bytes / seconds / 1_000_000.0
  format("%.1f MB/s", mb_per_sec)
end

def format_tokens_per_sec(tokens, seconds)
  tok_per_sec = tokens / seconds / 1_000_000.0
  format("%.2f M tok/s", tok_per_sec)
end

def count_tokens(lexer, input)
  stream = lexer.stream(input)
  count = 0
  until stream.eof?
    stream.advance
    count += 1
  end
  count
end

def benchmark_stream(lexer, input, iterations)
  Benchmark.realtime do
    iterations.times do
      stream = lexer.stream(input)
      stream.advance until stream.eof?
    end
  end
end

def benchmark_tokenize(lexer, input, iterations)
  Benchmark.realtime do
    iterations.times do
      lexer.tokenize(input)
    end
  end
end

def benchmark_lex_native(lexer, input, iterations)
  Benchmark.realtime do
    iterations.times do
      lexer.lowlevel_each(input) { |_tok, _start, _len| } # rubocop:disable Lint/EmptyBlock
    end
  end
end

# Load lexers
puts "Loading lexers..."
JSON_LEXER = LexerKit::CLI.load_builder(File.expand_path("../examples/languages/json.rb", __dir__)).compile
JS_LEXER = LexerKit::CLI.load_builder(File.expand_path("../examples/languages/ecmascript.rb", __dir__)).compile

SIZES = [1_000, 10_000, 50_000].freeze
WARMUP = 3
ITERATIONS = 10

puts
puts "=" * 60
puts "LexerKit Throughput Benchmark"
puts "=" * 60

# JSON Benchmark
puts
puts "JSON Lexer"
puts "-" * 60

SIZES.each do |size|
  input = TestData.json(size)
  input_kb = input.bytesize / 1024.0
  token_count = count_tokens(JSON_LEXER, input)

  # Warmup
  WARMUP.times do
    benchmark_stream(JSON_LEXER, input, 1)
    benchmark_tokenize(JSON_LEXER, input, 1)
    benchmark_lex_native(JSON_LEXER, input, 1)
  end

  stream_time = benchmark_stream(JSON_LEXER, input, ITERATIONS)
  tokenize_time = benchmark_tokenize(JSON_LEXER, input, ITERATIONS)
  lex_native_time = benchmark_lex_native(JSON_LEXER, input, ITERATIONS)

  stream_avg = stream_time / ITERATIONS
  tokenize_avg = tokenize_time / ITERATIONS
  lex_native_avg = lex_native_time / ITERATIONS

  puts
  puts "  Size: #{size} items (#{format('%.1f', input_kb)} KB, #{token_count} tokens)"
  puts "    stream:     #{format_throughput(input.bytesize, stream_avg)} (#{format_tokens_per_sec(token_count, stream_avg)})"
  puts "    tokenize:   #{format_throughput(input.bytesize, tokenize_avg)} (#{format_tokens_per_sec(token_count, tokenize_avg)})"
  puts "    lex_native: #{format_throughput(input.bytesize, lex_native_avg)} (#{format_tokens_per_sec(token_count, lex_native_avg)})"
end

# ECMAScript Benchmark
puts
puts "ECMAScript Lexer"
puts "-" * 60

SIZES.each do |size|
  input = TestData.javascript(size)
  input_kb = input.bytesize / 1024.0
  token_count = count_tokens(JS_LEXER, input)

  # Warmup
  WARMUP.times do
    benchmark_stream(JS_LEXER, input, 1)
    benchmark_tokenize(JS_LEXER, input, 1)
    benchmark_lex_native(JS_LEXER, input, 1)
  end

  stream_time = benchmark_stream(JS_LEXER, input, ITERATIONS)
  tokenize_time = benchmark_tokenize(JS_LEXER, input, ITERATIONS)
  lex_native_time = benchmark_lex_native(JS_LEXER, input, ITERATIONS)

  stream_avg = stream_time / ITERATIONS
  tokenize_avg = tokenize_time / ITERATIONS
  lex_native_avg = lex_native_time / ITERATIONS

  puts
  puts "  Size: #{size} lines (#{format('%.1f', input_kb)} KB, #{token_count} tokens)"
  puts "    stream:     #{format_throughput(input.bytesize, stream_avg)} (#{format_tokens_per_sec(token_count, stream_avg)})"
  puts "    tokenize:   #{format_throughput(input.bytesize, tokenize_avg)} (#{format_tokens_per_sec(token_count, tokenize_avg)})"
  puts "    lex_native: #{format_throughput(input.bytesize, lex_native_avg)} (#{format_tokens_per_sec(token_count, lex_native_avg)})"
end

puts
puts "=" * 60
puts "Done"
puts "=" * 60
