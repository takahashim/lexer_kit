#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../../lib/lexer_kit"

graphql_lexer = LexerKit.build do
  # Comment (from # to end of line)
  token :COMMENT, /#[^\n]*/, skip: true

  # Whitespace (skip)
  # In GraphQL, commas are also treated as insignificant separators
  token :WHITESPACE, /[ \t\r\n,]+/, skip: true

  # Multi-character symbols (define first)
  token :SPREAD, "..." # Fragment spread

  # Single-character symbols
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LPAREN,   "("
  token :RPAREN,   ")"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :COLON,    ":"
  token :BANG,     "!"   # Non-null
  token :DOLLAR,   "$"   # Variable
  token :AT,       "@"   # Directive
  token :EQ,       "="
  token :AMP,      "&"   # Interface implementation
  token :PIPE,     "|"   # Union type

  # Block string (triple quotes) - define first
  # [^"]     : any character except "
  # "[^"]    : " followed by non-"
  # ""[^"]   : "" followed by non-"
  # ("|"")?  : handle content ending with " or ""
  token :BLOCK_STRING, /"""(?:[^"]|"[^"]|""[^"])*(?:"|"")?"""/

  # Regular string
  token :STRING, /"(?:[^"\\]|\\.)*"/

  # Numbers (integer and floating-point)
  token :FLOAT,  /-?(?:0|[1-9]\d*)(?:\.\d+)?[eE][+-]?\d+/  # Exponent required
  token :FLOAT2, /-?(?:0|[1-9]\d*)\.\d+/                   # Decimal point required
  token :INT,    /-?(?:0|[1-9]\d*)/

  # Name (identifier, includes keywords)
  token :NAME, /[_A-Za-z][_0-9A-Za-z]*/

  # Keywords (auto-detected when matching NAME pattern)
  define_keywords :query, :mutation, :subscription, :fragment, :on
  define_keywords :type, :input, :enum, :interface, :union, :scalar
  define_keywords :extend, :implements, :directive, :schema
  define_keywords :true, :false, :null

  # Error token
  error :INVALID
end.compile

input = <<~GRAPHQL
  query GetUser($id: ID!) {
    user(id: $id) {
      name
      email
      posts(first: 10) @include(if: true) {
        title
      }
    }
  }
GRAPHQL

puts "=== GraphQL Lexer Example ==="
puts "Input:"
puts input
puts "Tokens:"
graphql_lexer.lowlevel_each(input) do |token_id, start, length|
  name = graphql_lexer.token_name(token_id)
  text = input.byteslice(start, length)
  puts "  #{name.to_s.ljust(10)} #{text.inspect}"
end

puts
puts "=== GraphQL SDL Example ==="

schema = <<~GRAPHQL
  type User {
    id: ID!
    name: String!
    email: String
    posts: [Post!]!
  }

  type Post {
    id: ID!
    title: String!
    author: User!
  }
GRAPHQL

puts "Schema:"
puts schema
puts "Tokens:"
graphql_lexer.lowlevel_each(schema) do |token_id, start, length|
  name = graphql_lexer.token_name(token_id)
  text = schema.byteslice(start, length)
  puts "  #{name.to_s.ljust(10)} #{text.inspect}"
end
