#!/usr/bin/env ruby
# frozen_string_literal: true

# JSON Lexer Example (On-demand Token API)
#
# Demonstrates the high-performance on-demand token API.
# This approach has zero overhead in the normal case (no errors),
# and only creates Token objects when needed.

require_relative "../lib/lexer_kit"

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

def lex_json_ondemand(lexer, input, filename: nil)
  tokens = []
  errors = []

  lexer.lowlevel_each(input) do |tok, start, len|
    if lexer.error_token?(tok)
      # Only create Token object for errors
      errors << { tok: tok, start: start, len: len }
    else
      # Store minimal info for normal tokens
      tokens << { name: lexer.token_name(tok), start: start, len: len }
    end
  end

  # Coalesce consecutive errors and create Token objects only if needed
  if errors.any?
    coalesced = []
    errors.each do |err|
      if coalesced.any? && coalesced.last[:end] == err[:start]
        coalesced.last[:end] = err[:start] + err[:len]
      else
        coalesced << { start: err[:start], end: err[:start] + err[:len] }
      end
    end

    # Now create rich error info
    error_tokens = coalesced.map do |err|
      # Create a single token for the coalesced error
      lexer.make_token(
        lexer.token_id(:INVALID),
        err[:start],
        err[:end] - err[:start],
        input: input,
        filename: filename
      )
    end

    { tokens: tokens, errors: error_tokens }
  else
    { tokens: tokens, errors: [] }
  end
end

def print_result(result, input)
  if result[:errors].empty?
    puts "Lexing successful: #{result[:tokens].size} tokens"
    puts
    result[:tokens].first(10).each do |tok|
      text = input.byteslice(tok[:start], tok[:len])
      puts "  #{tok[:name].to_s.ljust(10)} #{text.inspect}"
    end
    puts "  ..." if result[:tokens].size > 10
  else
    puts "Lexing failed with #{result[:errors].size} error(s):"
    puts
    result[:errors].each do |token|
      puts token.render_diagnostic("unexpected token #{token.text.inspect}")
      puts
    end
  end
end

# Example 1: Valid JSON (zero overhead)
puts "=" * 60
puts "Example 1: Valid JSON (zero overhead path)"
puts "=" * 60
valid_json = '{"name": "Alice", "age": 30, "active": true}'
puts "Input: #{valid_json}"
puts
result = lex_json_ondemand(json_lexer, valid_json, filename: "data.json")
print_result(result, valid_json)
puts

# Example 2: JSON with errors (Token created on demand)
puts "=" * 60
puts "Example 2: JSON with Errors (Token created on demand)"
puts "=" * 60
invalid_json = '{"name": "Alice", "emoji": @invalid}'
puts "Input: #{invalid_json}"
puts
result = lex_json_ondemand(json_lexer, invalid_json, filename: "data.json")
print_result(result, invalid_json)

# Example 3: Multi-line with errors
puts "=" * 60
puts "Example 3: Multi-line JSON with Errors"
puts "=" * 60
multi_error_json = <<~JSON
  {
    "users": [
      {"name": "Alice", "role": @admin},
      {"name": "Bob", "role": #guest}
    ]
  }
JSON
puts "Input:"
puts multi_error_json
result = lex_json_ondemand(json_lexer, multi_error_json, filename: "users.json")
print_result(result, multi_error_json)
