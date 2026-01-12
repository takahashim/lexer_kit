#!/usr/bin/env ruby
# frozen_string_literal: true

# Protocol Buffers (.proto) lexer sample.
#
# Covers proto3 syntax (proto2 も大半共通) を想定。
# - コメント: // と /* ... */
# - 文字列: "..." と '...'（エスケープ込み）
# - 数値: decimal / hex / float / exponent
# - キーワード: message, enum, repeated など
# - 記号: {}, [], (), =, ;, <>, , etc.
#
# 使い方:
#   lexer_kit compile examples/languages/proto.rb
#   lexer_kit lex proto.lkt1 sample.proto

LexerKit.build do
  # コメント
  token :LINE_COMMENT, %r{//[^\n]*},         skip: true
  scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

  # 空白
  token :WHITESPACE, /[ \t\r\n\f]+/, skip: true

  # 文字列（proto は単一/二重引用符どちらも許可）
  string_char = "[^\"\\\\\x00-\x1F]|\\\\[\"'\\\\/btnfr]|\\\\u[0-9a-fA-F]{4}"
  token :STRING_DOUBLE, Regexp.new("\"(?:#{string_char})*\"".b, Regexp::NOENCODING)
  string_char_sq = "[^'\\\\\x00-\x1F]|\\\\[\"'\\\\/btnfr]|\\\\u[0-9a-fA-F]{4}"
  token :STRING_SINGLE, Regexp.new("'(?:#{string_char_sq})*'".b, Regexp::NOENCODING)

  # 数値
  token :NUMBER_HEX, /[-+]?0[xX][0-9a-fA-F]+/
  token :NUMBER_FLOAT, /[-+]?(?:\d+\.\d*|\.\d+)(?:[eE][+-]?\d+)?/
  token :NUMBER_SCI, /[-+]?\d+(?:[eE][+-]?\d+)/
  token :NUMBER_INT, /[-+]?(?:0|[1-9]\d*)/

  # 識別子
  token :IDENT, /[A-Za-z_][A-Za-z0-9_]*/

  # キーワード
  define_keywords :syntax, :import, :package, :option, :message, :enum,
                  :service, :rpc, :returns, :stream, :reserved,
                  :repeated, :optional, :required, :oneof, :map,
                  :public, :weak, :true, :false, :bytes, :string,
                  :double, :float, :int32, :int64, :uint32, :uint64,
                  :sint32, :sint64, :fixed32, :fixed64,
                  :sfixed32, :sfixed64, :bool

  # 記号
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :LPAREN,   "("
  token :RPAREN,   ")"
  token :LANGLE,   "<"
  token :RANGLE,   ">"
  token :EQUAL,    "="
  token :SEMICOLON,";"
  token :COMMA,    ","
  token :COLON,    ":"
  token :DOT,      "."
  token :SLASH,    "/"

  error :INVALID
end
