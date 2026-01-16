#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../../lib/lexer_kit"
require_relative "../../lib/lexer_kit/cli"

# Load and compile the GraphQL lexer
GRAPHQL_DSL_PATH = File.expand_path("../languages/graphql.rb", __dir__)
GRAPHQL_LEXER = LexerKit::CLI.load_builder(GRAPHQL_DSL_PATH).compile

# Demo 1: GraphQL Query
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
GRAPHQL_LEXER.lowlevel_each(input) do |token_id, start, length|
  name = GRAPHQL_LEXER.token_name(token_id)
  text = input.byteslice(start, length)
  puts "  #{name.to_s.ljust(10)} #{text.inspect}"
end

puts
puts "=== GraphQL SDL Example ==="

# Demo 2: GraphQL Schema Definition Language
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
GRAPHQL_LEXER.lowlevel_each(schema) do |token_id, start, length|
  name = GRAPHQL_LEXER.token_name(token_id)
  text = schema.byteslice(start, length)
  puts "  #{name.to_s.ljust(10)} #{text.inspect}"
end
