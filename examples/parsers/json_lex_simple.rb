#!/usr/bin/env ruby
# frozen_string_literal: true

# JSON Lexer Example
#
# Compile .lkt1 first:
#   lexer_kit compile examples/languages/json.rb -o examples/blobs/json.lkt1

require_relative "../../lib/lexer_kit"

class JsonParser
  def initialize
    # Load from examples/blobs directory
    lexer_path = File.expand_path("../blobs/json.lkt1", __dir__)
    @lexer = LexerKit.load_lexer(lexer_path)
  end

  def tokenize(input)
    tokens = []
    @lexer.lowlevel_each(input) do |token_id, start, len|
      tokens << {
        name: @lexer.token_name(token_id),
        text: input.byteslice(start, len)
      }
    end
    tokens
  end
end

# Usage
parser = JsonParser.new
input = '{"name": "Alice", "age": 30}'

parser.tokenize(input).each do |tok|
  puts "#{tok[:name]}: #{tok[:text].inspect}"
end
