# frozen_string_literal: true

# JSON lexer DSL for CLI testing
LexerKit.build do
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :COLON,    ":"
  token :COMMA,    ","

  token :TRUE,  "true"
  token :FALSE, "false"
  token :NULL,  "null"

  token :STRING, /"(?:[^"\\]|\\.)*"/
  token :NUMBER, /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/
  token :WHITESPACE, /[ \t\r\n]+/, skip: true

  error :INVALID
end
