# frozen_string_literal: true

# Jsonnet lexer (https://jsonnet.org/)
#
# 特徴:
# - C/JS 風コメント (//, /* */)
# - JSON 互換の文字列/数値
# - Jsonnet キーワード (local, import, importstr など)
# - Text block (||| ... |||) をサポート

LexerKit.build do
  # コメント
  token :LINE_COMMENT, %r{//[^\n]*}, skip: true
  token :HASH_COMMENT, /#[^\n]*/, skip: true
  scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

  # 空白
  token :WHITESPACE, /[ \t\r\n\f]+/, skip: true

  # 文字列 (ダブルクォート、シングルクォート)
  scan_until :STRING, open: '"', close: '"', escape: '\\"'
  scan_until :STRING, open: "'", close: "'", escape: "\\'"

  # Verbatim 文字列 (@"..." or @'...')
  scan_until :VERBATIM_STRING, open: '@"', close: '"', escape: '""'
  scan_until :VERBATIM_STRING, open: "@'", close: "'", escape: "''"

  # Text block (||| ... |||)
  text_block :TEXT_BLOCK_TRIM,
             open: "|||-",
             close: "|||",
             indent: :same_or_less,
             escape: "||||"
  text_block :TEXT_BLOCK,
             open: "|||",
             close: "|||",
             indent: :same_or_less,
             escape: "||||"

  # 数値 (JSON と同様)
  token :NUMBER, /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/

  # 識別子
  token :IDENT, /[A-Za-z_][A-Za-z0-9_]*/

  # キーワード
  define_keywords :assert, :break, :else, :error, :false, :for, :function,
                  :if, :import, :importstr, :in, :local, :null, :self,
                  :super, :tailstrict, :then, :true

  # 演算子・記号 (長いものから)
  token :PLUS_DOUBLE_COLON, "+::"
  token :PLUS_COLON, "+:"
  token :PLUS_ASSIGN,     "+="
  token :MINUS_ASSIGN,    "-="
  token :MUL_ASSIGN,      "*="
  token :DIV_ASSIGN,      "/="
  token :MOD_ASSIGN,      "%="
  token :BIT_OR_ASSIGN,   "|="
  token :BIT_AND_ASSIGN,  "&="
  token :BIT_XOR_ASSIGN,  "^="
  token :SHIFT_LEFT,      "<<"
  token :SHIFT_RIGHT,     ">>"
  token :LOGICAL_AND,     "&&"
  token :LOGICAL_OR,      "||"
  token :EQUALS,          "=="
  token :NOT_EQUALS,      "!="
  token :LESS_EQUAL,      "<="
  token :GREATER_EQUAL,   ">="
  token :DOUBLE_COLON,    "::"
  token :ARROW,           "=>"

  token :PLUS,        "+"
  token :MINUS,       "-"
  token :ASTERISK,    "*"
  token :SLASH,       "/"
  token :PERCENT,     "%"
  token :AMPERSAND,   "&"
  token :PIPE,        "|"
  token :CARET,       "^"
  token :BANG,        "!"
  token :QUESTION,    "?"
  token :ASSIGN,      "="
  token :DOT,         "."
  token :COMMA,       ","
  token :COLON,       ":"
  token :SEMICOLON,   ";"
  token :LBRACE,      "{"
  token :RBRACE,      "}"
  token :LBRACKET,    "["
  token :RBRACKET,    "]"
  token :LPAREN,      "("
  token :RPAREN,      ")"
  token :LESS_THAN,   "<"
  token :GREATER_THAN, ">"

  # Error handling is automatic (:INVALID)
end
