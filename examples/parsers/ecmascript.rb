#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require_relative "../../lib/lexer_kit"

class ECMAScriptParseError < StandardError; end

Token = Struct.new(:name, :text, :line, :col, :offset) do
  def inspect
    "#<Token #{name} #{text.inspect} @#{line}:#{col}>"
  end
end

# ECMAScript (JavaScript) Parser
#
# A minimal ECMAScript parser built on top of the LexerKit ECMAScript lexer.
# This is a skeleton implementation demonstrating how to use the lexer.
#
# Usage:
#   ruby examples/parsers/ecmascript.rb script.js
#
class ECMAScriptParser
  def initialize(lexer: nil)
    @lexer = lexer || LexerKit.load_lexer(File.expand_path("../blobs/ecmascript.lkt1", __dir__))
  end

  # Parse source code and return an array of tokens
  # Full AST parsing would be implemented here in a complete parser
  def parse(source)
    tokens = tokenize(source)

    # TODO: Implement actual parsing logic
    # For now, just return the token stream
    {
      type: "Program",
      tokens: tokens.map { |t| { type: t.name, text: t.text, line: t.line, col: t.col } }
    }
  end

  private

  # Tokenize input source using stream API
  def tokenize(source)
    tokens = []
    src = LexerKit::Core::Source.new(source)
    src.line_index!

    stream = @lexer.stream(source)

    until stream.eof?
      name = stream.token_name
      text = stream.text
      start = stream.start
      line, col = src.line_col(start)

      tokens << Token.new(name, text, line, col, start)
      stream.advance
    end

    tokens
  end
end

# Demo
if __FILE__ == $PROGRAM_NAME
  if ARGV.empty?
    puts "Usage: #{$PROGRAM_NAME} <script.js>"
    exit 1
  end

  source = File.read(ARGV[0])
  parser = ECMAScriptParser.new

  begin
    result = parser.parse(source)
    puts JSON.pretty_generate(result)
  rescue ECMAScriptParseError => e
    warn "Parse error: #{e.message}"
    exit 1
  end
end
