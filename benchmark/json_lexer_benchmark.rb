#!/usr/bin/env ruby
# frozen_string_literal: true

# Add lib directory to load path for C extension
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))

require "benchmark/ips"
require "strscan"
require "json"
require "lexer_kit"

# =============================================================================
# StringScanner-based JSON Lexer (Baseline)
# =============================================================================
class StringScannerJsonLexer
  TOKENS = {
    lbrace: /\{/,
    rbrace: /\}/,
    lbracket: /\[/,
    rbracket: /\]/,
    colon: /:/,
    comma: /,/,
    string: /"(?:[^"\\]|\\.)*"/,
    number: /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/,
    true: /true/,
    false: /false/,
    null: /null/,
    whitespace: /[ \t\r\n]+/
  }.freeze

  def lowlevel_each(input)
    scanner = StringScanner.new(input)
    until scanner.eos?
      matched = false
      TOKENS.each do |name, pattern|
        if scanner.scan(pattern)
          yield name, scanner.pos - scanner.matched_size, scanner.matched_size unless name == :whitespace
          matched = true
          break
        end
      end
      raise "Unexpected character at #{scanner.pos}: #{scanner.peek(10).inspect}" unless matched
    end
  end
end

# =============================================================================
# LexerKit JSON Lexer
# =============================================================================
def build_lexer_kit_json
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
def generate_json_data(target_size_kb)
  # Generate a batch of items and repeat to reach target size
  batch_size = 1000
  batch = (0...batch_size).map do |i|
    { "id" => i, "name" => "item_#{i}", "email" => "user#{i}@example.com", "active" => i.even?, "score" => (i * 1.5) % 100 }
  end

  items = []
  loop do
    items.concat(batch.map { |item| item.merge("id" => items.size + item["id"]) })
    json = JSON.generate({ "items" => items })
    break json if json.bytesize >= target_size_kb * 1024
  end
end

def format_number(n)
  n.to_i.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

# =============================================================================
# Main
# =============================================================================
puts
puts "LexerKit JSON Lexer Benchmark"
puts "=" * 60
puts

# Parse command line arguments
# Usage: ruby json_lexer_benchmark.rb [SIZE_MB]
size_mb = (ARGV.find { |a| a =~ /^\d+$/ } || 10).to_i
puts "Generating test data (#{size_mb}MB)..."
input = generate_json_data(size_mb * 1024)
size_str = if input.bytesize >= 1024 * 1024
             "#{(input.bytesize / 1024.0 / 1024.0).round(2)} MB"
           else
             "#{(input.bytesize / 1024.0).round(1)} KB"
           end
puts "Input size: #{size_str}"

# Count tokens
token_count = 0
StringScannerJsonLexer.new.lowlevel_each(input) { |_, _, _| token_count += 1 }
puts "Total tokens: #{format_number(token_count)}"
puts

# Build lexers
puts "Building lexers..."
ss_lexer = StringScannerJsonLexer.new
lk_lexer = build_lexer_kit_json

# C extension is auto-loaded by compile
puts "C extension: #{lk_lexer.native? ? 'loaded' : 'not available'}"
puts

# Run benchmark
puts "Running benchmark..."
puts "-" * 60

Benchmark.ips do |x|
  x.config(warmup: 2, time: 5)

  x.report("StringScanner") do
    count = 0
    ss_lexer.lowlevel_each(input) { |_, _, _| count += 1 }
  end

  if lk_lexer.native?
    x.report("LexerKit (C)") do
      count = 0
      lk_lexer.lowlevel_each(input) { |_, _, _| count += 1 }
    end
  end

  x.compare!
end
