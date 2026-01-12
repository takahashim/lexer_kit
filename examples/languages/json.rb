#!/usr/bin/env ruby
# frozen_string_literal: true

# JSON Lexer DSL
#
# Compile: lexer_kit compile examples/languages/json.rb

LexerKit.build do
  # Structural symbols (single characters)
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :COLON,    ":"
  token :COMMA,    ","

  # Literal keywords
  token :TRUE,  "true"
  token :FALSE, "false"
  token :NULL,  "null"

  # String: enclosed in double quotes with escape sequences (RFC 8259 compliant)
  # [^"\\\x00-\x1F]     : any character except ", \, and control characters (U+0000-U+001F)
  # \\["\\/bfnrt]       : allowed single-character escapes: \" \\ \/ \b \f \n \r \t
  # \\u[0-9a-fA-F]{4}   : Unicode escape sequence \uXXXX
  # Note: Use double quotes for \x escapes to be interpreted as actual bytes
  string_char = "[^\"\\\\\x00-\x1F]|\\\\[\"\\\\/bfnrt]|\\\\u[0-9a-fA-F]{4}"
  token :STRING, Regexp.new("\"(?:#{string_char})*\"".b, Regexp::NOENCODING)

  # Number: integer, decimal, and exponential notation
  # -?             : optional minus sign
  # (?:0|[1-9]\d*) : 0 or non-zero-leading digits
  # (?:\.\d+)?     : optional decimal part
  # (?:[eE][+-]?\d+)? : optional exponent part
  token :NUMBER, /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/

  # Whitespace: skip and ignore
  token :WHITESPACE, /[ \t\r\n]+/, skip: true

  # Error: characters that don't match any pattern
  error :INVALID
end
