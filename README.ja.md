# LexerKit

Ruby向け高性能lexerツールキットです。
DFAベースのトークナイザを簡潔なDSLで定義し、C拡張による高速な字句解析を実現します。

## 特徴

- シンプルなDSL: 直感的なRuby DSLでlexerを定義
- 高速実行: C拡張によるネイティブ実行（Pure Rubyフォールバックあり）
- ゼロアロケーション: トークンは `(token_id, start, length)` の3値で返却
- シリアライズ対応: コンパイル済みlexerをファイルに保存・読み込み
- 正規表現サポート: 正規表現パターンを自動的にDFAにコンパイル

## インストール

```ruby
# Gemfile
gem 'lexer_kit'
```

```bash
bundle install
```

## クイックスタート

### 基本的な使い方

```ruby
require 'lexer_kit'

# lexerを定義
builder = LexerKit.build do
  token :NUMBER,     /[0-9]+/
  token :PLUS,       "+"
  token :MINUS,      "-"
  token :STAR,       "*"
  token :SLASH,      "/"
  token :LPAREN,     "("
  token :RPAREN,     ")"
  token :WHITESPACE, /[ \t\n]+/, skip: true
  error :INVALID
end

# コンパイル
lexer = builder.compile

# レキシング実行
input = "12 + 34 * (56 - 78)"

lexer.lowlevel_each(input) do |token_id, start, length|
  name = lexer.token_name(token_id)
  text = input.byteslice(start, length)
  puts "#{name}: #{text.inspect}"
end
```

出力:
```
NUMBER: "12"
PLUS: "+"
NUMBER: "34"
STAR: "*"
LPAREN: "("
NUMBER: "56"
MINUS: "-"
NUMBER: "78"
RPAREN: ")"
```

## DSLリファレンス

### token - トークン定義

```ruby
token :TOKEN_NAME, pattern, options
```

#### パターン

- 文字列: 固定文字列にマッチ
- 正規表現: 正規表現パターンにマッチ（DFAにコンパイル）

```ruby
# 固定文字列
token :ARROW,    "->"
token :LBRACE,   "{"

# 正規表現
token :IDENT,    /[a-zA-Z_][a-zA-Z0-9_]*/
token :NUMBER,   /[0-9]+(\.[0-9]+)?/
token :STRING,   /"[^"]*"/
```

#### サポートされる正規表現構文

| 構文 | 説明 | 例 |
|------|------|-----|
| リテラル | そのままの文字にマッチ | `abc` |
| `.` | 改行以外の任意の1文字 | `a.c` |
| `[abc]` | 文字クラス（いずれか1文字） | `[aeiou]` |
| `[a-z]` | 範囲指定 | `[0-9A-Fa-f]` |
| `[^abc]` | 否定文字クラス | `[^"\\]` |
| `\d` `\D` | 数字 / 非数字 | `\d+` |
| `\w` `\W` | 単語文字 / 非単語文字 | `\w+` |
| `\s` `\S` | 空白 / 非空白 | `\s*` |
| `\n` `\r` `\t` | 改行、復帰、タブ | `\r?\n` |
| `*` | 0回以上の繰り返し | `a*` |
| `+` | 1回以上の繰り返し | `a+` |
| `?` | 0回または1回 | `a?` |
| `{n}` `{n,}` `{n,m}` | 回数指定 | `a{2,4}` |
| `\|` | 選択（いずれか） | `cat\|dog` |
| `(...)` | グループ化 | `(ab)+` |
| `(?:...)` | 非キャプチャグループ | `(?:ab)+` |
| `\\` | エスケープ | `\.` `\\` |
| `\xHH` | 16進エスケープ | `\x41` (= "A") |
| `\uHHHH` | Unicodeエスケープ | `\u3042` (= "あ") |
| `/pattern/i` | 大文字小文字を無視 | `/select/i` |

#### 非対応の正規表現機能

LexerKitは正規表現をDFA（決定性有限オートマトン）にコンパイルするため、バックトラックを必要とする機能はサポートしていません:

| 機能 | 理由 |
|------|------|
| `^` `$` `\A` `\z` | アンカー - lexerは常に現在位置からマッチ |
| `\b` `\B` | 単語境界 - コンテキスト認識が必要 |
| `(?=...)` `(?!...)` | 先読み - バックトラックが必要 |
| `(?<=...)` `(?<!...)` | 後読み - バックトラックが必要 |
| `\1` `\2` | 後方参照 - バックトラックが必要 |
| `*?` `+?` `??` | 非貪欲量指定子 - DFAは常に最長一致 |
| `(?i)` | インラインフラグ - `/pattern/i` を使用 |
| `\p{L}` `\P{L}` | Unicodeプロパティ |
| `[[:alpha:]]` | POSIX文字クラス |
| `(?P<name>...)` | 名前付きキャプチャグループ |

**注意**: 非貪欲量指定子（`*?`, `+?`）はパースされますが、DFAは常に最長一致を行うため、貪欲量指定子と同じ動作になります。

#### オプション

| オプション | 型 | 説明 |
|-----------|-----|------|
| `skip` | Boolean | `true`の場合、トークンを発行せずスキップ |
| `push` | Symbol | マッチ後に指定モードをスタックにプッシュ |
| `pop` | Boolean | `true`の場合、マッチ後にモードをポップ |

```ruby
# スキップ（空白やコメント）
token :WHITESPACE, /[ \t]+/, skip: true
token :COMMENT,    /#[^\n]*/, skip: true

# モード切り替え
token :DQUOTE, '"', push: :string_mode
```

### error - エラートークン

マッチしない文字に対するフォールバックトークンを定義します。

```ruby
error :INVALID
```

エラートークンは1文字ずつマッチし、どのパターンにもマッチしなかった場合に発行されます。

### keyword - キーワード定義

識別子トークンの中からキーワードを区別する場合に使用します。

```ruby
# 個別定義
keyword :IF,    "if"
keyword :ELSE,  "else"
keyword :WHILE, "while"

# 一括定義（小文字シンボルから大文字トークン名を生成）
define_keywords :if, :else, :while, :for, :return
# => keyword(:IF, "if"), keyword(:ELSE, "else"), ...
```

### mode - モード定義

文脈依存のレキシングのためにモードを定義します。

```ruby
LexerKit.build do
  # デフォルトモード
  token :DQUOTE, '"', push: :string
  token :IDENT,  /[a-z]+/
  error :INVALID

  # 文字列モード
  mode :string do
    token :STRING_CONTENT, /[^"\\]+/
    token :ESCAPE,         /\\./
    token :DQUOTE,         '"', pop: true
  end
end
```

### scan_until - ブロックコメントなど

終了デリミタまでテキストをスキャンします。ブロックコメントに最適です。

```ruby
LexerKit.build do
  # ブロックコメント /* ... */
  scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

  token :LINE_COMMENT, %r{//[^\n]*}, skip: true
  token :IDENT, /[a-z]+/
  error :INVALID
end
```

### delimited - デリミタ区切りテキスト（テンプレート用）

テンプレートエンジンのようなデリミタで区切られたテキストを処理します。

```ruby
LexerKit.build do
  delimited :TEXT, delimiter: "{{" do
    token :IDENT, /[a-zA-Z_]+/
    token :DOT,   "."
    token :CLOSE, "}}", pop: true
  end
  error :INVALID
end
```

### utf8_range - Unicode文字範囲

Unicode文字範囲（日本語、CJKなど）にマッチするヘルパーです。

```ruby
LexerKit.build do
  # ひらがな
  token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")

  # CJK漢字（コードポイント指定）
  token :CJK, LexerKit.utf8_range(0x4E00..0x9FFF)

  # 複数範囲
  token :JP_CHAR, LexerKit.utf8_range("ぁ".."ん", "ァ".."ヶ")

  error :INVALID
end
```

### version - バージョン設定

シリアライズ時のバージョン番号を設定します。

```ruby
LexerKit.build do
  version 2  # カスタムバージョン番号
  # ...
end
```

## コンパイル済みlexerの操作

### トークン情報

```ruby
lexer = builder.compile

# トークン名一覧
lexer.tokens        # => [:NUMBER, :PLUS, :MINUS, ...]

# ID → 名前
lexer.token_name(0) # => :NUMBER

# 名前 → ID
lexer.token_id(:PLUS) # => 1

# バージョン
lexer.version       # => 1
```

### レキシング

```ruby
# ブロック形式（推奨）
lexer.lowlevel_each(input) do |token_id, start, length|
  # token_id: トークンのID（整数）
  # start:    開始バイト位置
  # length:   バイト長
end
```

重要: `start`と`length`はバイト位置です。マルチバイト文字を含む入力では注意が必要です。

```ruby
input = "変数 = 123"
lexer.lowlevel_each(input) do |token_id, start, length|
  text = input.byteslice(start, length)
  # input[start, length] ではなく byteslice を使用
end
```

### オンデマンドToken API

エラー処理を行いつつ、正常ケースではゼロオーバーヘッドを実現するAPIです:

```ruby
lexer.lowlevel_each(input) do |token_id, start, length|
  if lexer.error_token?(token_id)
    # 必要なときだけTokenオブジェクトを生成
    token = lexer.make_token(token_id, start, length, input: input, filename: "test.txt")
    puts token.render_diagnostic("予期しない文字です")
  end
end
```

オンデマンドAPIは以下を提供します:

```ruby
# エラートークンかどうかを高速判定
lexer.error_token?(token_id) # => true/false

# 必要なときだけTokenオブジェクトを生成
token = lexer.make_token(token_id, start, length, input: input, filename: "test.txt")
token.id       # Integer
token.name     # :WORD, :NUMBER, など
token.text     # String
token.start    # バイトオフセット
token.len      # 長さ
token.line     # 行番号（1始まり）
token.col      # 列番号（1始まり）
token.error?   # エラートークンかどうか
```

エラーがない場合はTokenオブジェクトが生成されないため、オーバーヘッドはほぼゼロです。

## シリアライズ

コンパイル済みlexerをファイルに保存し、後で読み込むことができます。

### JSON形式（lkt1）

```ruby
# 保存
lexer = builder.compile
json = LexerKit::Core.dump(lexer)
File.write("lexer.json", json)

# 読み込み
json = File.read("lexer.json")
lexer = LexerKit::Core.load(json)
```

lkt1形式は以下の構造を持ちます:
- zlib (Deflate) で圧縮
- Base64エンコーディング
- SHA256チェックサム付き

### バイナリ形式

より低レベルな操作が必要な場合:

```ruby
# バイナリエンコード
binary = lexer.to_binary

# バイナリデコード
lexer = LexerKit::IR::CompiledProgram.from_binary(binary)
```

## チュートリアル

### 例: JSON lexer

JSONは構造がシンプルで、lexerの基本を学ぶのに最適です。

#### JSONの構文要素

```json
{
  "name": "Alice",
  "age": 30,
  "active": true,
  "scores": [85, 92, 78],
  "address": null
}
```

JSONのトークンは以下の種類に分類できます:

| 種類 | トークン |
|------|----------|
| 構造記号 | `{` `}` `[` `]` `:` `,` |
| リテラル | `true` `false` `null` |
| 文字列 | `"..."` |
| 数値 | `123` `-45.67` `1.2e10` |
| 空白 | スペース、タブ、改行（スキップ） |

#### lexer定義

```ruby
require 'lexer_kit'

json_lexer = LexerKit.build do
  # 構造記号（単一文字）
  token :LBRACE,   "{"
  token :RBRACE,   "}"
  token :LBRACKET, "["
  token :RBRACKET, "]"
  token :COLON,    ":"
  token :COMMA,    ","

  # リテラルキーワード（固定文字列）
  token :TRUE,  "true"
  token :FALSE, "false"
  token :NULL,  "null"

  # 文字列: ダブルクォートで囲まれ、エスケープシーケンスを含む
  # (?:...) は非キャプチャグループ
  # [^"\\]  : " と \ 以外の任意の文字
  # \\.     : \ に続く任意の1文字（エスケープ）
  token :STRING, /"(?:[^"\\]|\\.)*"/

  # 数値: 整数、小数、指数表記に対応
  # -?              : オプションの負号
  # (?:0|[1-9]\d*)  : 0 または 先頭が0でない数字列
  # (?:\.\d+)?      : オプションの小数部
  # (?:[eE][+-]?\d+)? : オプションの指数部
  token :NUMBER, /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/

  # 空白: スキップして無視
  token :WHITESPACE, /[ \t\r\n]+/, skip: true

  # エラー: どのパターンにもマッチしない文字
  error :INVALID
end.compile
```

#### 実行例

```ruby
input = '{"name": "Alice", "age": 30, "active": true}'

puts "トークン一覧:"
json_lexer.lowlevel_each(input) do |token_id, start, length|
  name = json_lexer.token_name(token_id)
  text = input.byteslice(start, length)
  puts "  #{name.to_s.ljust(10)} #{text.inspect}"
end
```

出力:
```
トークン一覧:
  LBRACE     "{"
  STRING     "\"name\""
  COLON      ":"
  STRING     "\"Alice\""
  COMMA      ","
  STRING     "\"age\""
  COLON      ":"
  NUMBER     "30"
  COMMA      ","
  STRING     "\"active\""
  COLON      ":"
  TRUE       "true"
  RBRACE     "}"
```

#### トークンストリームの活用

パーサーに渡すためのトークン配列を作成:

```ruby
Token = Struct.new(:type, :text, :start, :length)

def tokenize(lexer, input)
  tokens = []
  lexer.lowlevel_each(input) do |token_id, start, length|
    tokens << Token.new(
      lexer.token_name(token_id),
      input.byteslice(start, length),
      start,
      length
    )
  end
  tokens
end

tokens = tokenize(json_lexer, '{"x": 123}')
tokens.each { |t| puts "#{t.type}: #{t.text}" }
```

---

### lexerの保存と読み込み

コンパイル済みlexerをファイルに保存しておくと、起動時間を短縮できます:

```ruby
# 保存
json = LexerKit::Core.dump(json_lexer)
File.write("json_lexer.lkt1", json)

# 読み込み
json = File.read("json_lexer.lkt1")
loaded_lexer = LexerKit::Core.load(json)

# 同じように使える
loaded_lexer.lowlevel_each('{"x": 1}') do |tok, start, len|
  puts loaded_lexer.token_name(tok)
end
```

## パフォーマンス

### ベンチマーク

JSON lexerを使用したベンチマーク結果（10MB、約260万トークン）:

```
$ bundle exec ruby benchmark/json_lexer_benchmark.rb

Comparison:
        LexerKit (C):        2.6 i/s
       StringScanner:        0.2 i/s - 10.30x  slower
```

C拡張版は StringScanner の約10倍高速です。

### コンパイル時間 vs Blob読み込み

頻繁に起動するCLIツールでは、コンパイル時間が重要です。事前コンパイル済みのblobから読み込むと大幅に高速化できます:

| Lexer       | トークン数 | コンパイル | 読込    | 高速化 |
|-------------|-----------|-----------|---------|--------|
| JSON        | 13        | 8ms       | 0.5ms   | 16x    |
| ECMAScript  | 125       | 293ms     | 1.7ms   | 169x   |

複雑なlexer（50トークン以上）では、**blob読み込みはDSLコンパイルより100-200倍高速**です。

#### CLIツール向け推奨パターン

```ruby
LEXER_PATH = File.expand_path("lexer.lkt1", __dir__)

lexer = if File.exist?(LEXER_PATH)
          # 本番: 事前コンパイル済みblobから読み込み（高速）
          LexerKit::Core.load(File.read(LEXER_PATH))
        else
          # 開発時: DSLからコンパイル
          MyLanguage.compile
        end
```

ビルド時にblobファイルを生成:

```bash
ruby -e "require 'lexer_kit'; puts LexerKit::Core.dump(MyLexer.compile)" > lexer.lkt1
```

JSONとECMAScript用の事前コンパイル済みblobは `examples/blobs/` にあります。

### C拡張の有効化

C拡張が利用可能な場合、`compile`時に自動的にロードされます:

```ruby
lexer = builder.compile  # C拡張が自動でロードされる
lexer.native?            # => true（C拡張が利用可能な場合）
```

### ベストプラクティス

1. トークン定義の順序: 長いパターンを先に定義（`->` を `-` より先に）
2. スキップトークン: 不要なトークン（空白、コメント）は `skip: true` で
3. lexerの再利用: 同じlexerインスタンスを使い回す
4. バイトスライス: `input[start, length]` ではなく `input.byteslice(start, length)` を使用

## アーキテクチャ

```
+-------------------------------------------+
|                Ruby DSL                   |
|   (token, keyword, mode, error定義)       |
+-------------------------------------------+
                    |
                    v compile
+-------------------------------------------+
|             CompiledProgram               |
|   +----------+------------+------------+  |
|   | 命令列   | DFAテーブル| 定数プール |  |
|   |  (IR)    |(byte class)| (リテラル) |  |
|   +----------+------------+------------+  |
+-------------------------------------------+
                    |
                    v lex
+-------------------------------------------+
|          VM (C拡張 / Pure Ruby)           |
|   - 命令実行ループ                        |
|   - DFA遷移                               |
|   - yield (token_id, start, length)       |
+-------------------------------------------+
```

## ライセンス

MIT License
