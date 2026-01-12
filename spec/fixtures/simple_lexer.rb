# frozen_string_literal: true

# Simple lexer DSL for CLI testing
LexerKit.build do
  token :PLUS,  "+"
  token :MINUS, "-"
  token :NUMBER, /[0-9]+/
  token :WS, /[ \t]+/, skip: true
  error :INVALID
end
