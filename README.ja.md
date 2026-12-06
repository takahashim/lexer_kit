# LexerKit

LexerKitはRubyで使えるlexerツールキットです。
Ruby DSLでトークナイザを定義し、Rustネイティブ拡張で高速に字句解析できます。

## 特徴

- DSLベースのlexer定義（`token`, `keyword`, `mode`）
- 省アロケーションな高速ストリーム解析
- 診断が必要なときのみTokenオブジェクトを生成
- コンパイル済みlexerのシリアライズ（`.lkt1` / `.lkb1`）
- 正規表現パターンをDFAへコンパイル

## インストール

```ruby
# Gemfile
gem "lexer_kit"
```

```bash
bundle install
```

x86_64 と arm64 の Linux と macOS 向けに、Ruby 3.3、3.4、4.0 のビルド済み gem を公開しています。
それ以外の環境では、インストール時に拡張をソースからビルドします。これには Rust 1.95 以降が必要です。

## クイックスタート

```ruby
require "lexer_kit"

lexer = LexerKit.build do
  token :NUMBER, /[0-9]+/
  token :PLUS,   "+"
  token :MINUS,  "-"
  token :SPACE,  /[ \t\r\n]+/, skip: true
end.compile

stream = lexer.stream("12 + 34 - 5")
until stream.eof?
  puts "#{stream.token_name}: #{stream.text.inspect}"
  stream.advance
end
```

## Core DSL

### `token`

```ruby
token :IDENT,  /[a-zA-Z_][a-zA-Z0-9_]*/
token :ARROW,  "->"
token :SPACE,  /[ \t]+/, skip: true
token :DQUOTE, '"', push: :string
token :END_Q,  '"', pop: true
```

オプション:

- `skip: true` でトークンを出力せずスキップ
- `push: :mode_name` でモードをpush
- `pop: true` で現在モードをpop

### `keyword` / `define_keywords`

```ruby
token :IDENT, /[a-z_]+/
keyword :IF, "if"
define_keywords :else, :while, :return
```

### `mode`

```ruby
LexerKit.build do
  token :DQUOTE, '"', push: :string
  token :IDENT,  /[a-z]+/

  mode :string do
    token :CONTENT, /[^"\\]+/
    token :ESCAPE,  /\\./
    token :DQUOTE,  '"', pop: true
  end
end
```

### `scan_until` / `delimited`

```ruby
scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

delimited :TEXT, delimiter: "{{" do
  token :IDENT, /[a-zA-Z_]+/
  token :DOT,   "."
  token :CLOSE, "}}", pop: true
end
```

### `utf8_range`

```ruby
token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")
token :CJK,      LexerKit.utf8_range(0x4E00..0x9FFF)
```

## 正規表現に関する注意

- 一般的な構文（`[]`, 量指定子, グループ, alternation, エスケープ, `/.../i`）をサポートしています
- 非対応の構文は `LexerKit::ParseError` になります。先読みと後読み、後方参照、アンカー（`^`、`$`、`\A`、`\z`）、`\B`、POSIX 文字クラス、`/i` 以外のフラグが該当します
- `.` と否定文字クラスは1バイトにマッチします。マルチバイト文字には `utf8_range` を使ってください
- `*?`, `+?`, `??` はパースされますが最長一致として動作します（DFAの性質による制約）

## Stream API とエラー処理

`stream.start` と `stream.len` はバイトオフセットです。

```ruby
stream = lexer.stream(input)
until stream.eof?
  if stream.error?
    token = stream.make_token
    puts token.render_diagnostic("予期しない文字")
  end
  stream.advance
end
```

`LexerKit` はマッチしない入力を常に `:INVALID` として処理します。

## シリアライズ

起動時間短縮のため、lexerを事前コンパイルできます。

```ruby
lexer = builder.compile
LexerKit::Format::LKT1.save(lexer, path: "lexer.lkt1")
LexerKit::Format::LKB1.save(lexer, path: "lexer.lkb1")
```

```bash
lexer_kit compile lexer.rb -o lexer.lkt1
```

後で読み込み:

```ruby
lexer = LexerKit.load_lexer(File.expand_path("data/lexer.lkt1", __dir__))
```

## パフォーマンス概要

JSONベンチマーク（600KB入力、同梱ベンチマークスクリプト）:

- LexerKit: `95.2 i/s`
- StringScanner: `4.8 i/s` (約 `20x` 遅い)

## ライセンス

MIT License。
拡張には、[Makiri](https://github.com/takahashim/makiri) の Nupur を `vendor/nupur` に写して組み込んでいます。Nupur のライセンスは Apache License 2.0 です（`vendor/nupur/LICENSE`、`vendor/nupur/NOTICE`）。
