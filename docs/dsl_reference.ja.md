# LexerKit DSLリファレンス

LexerKitのDSL（ドメイン特化言語）でlexer（字句解析器）を定義するためのリファレンスです。

この文書はDSLの書き方を説明し、字句解析の挙動は要点だけを書きます。
どのトークンが選ばれるか、モードの切り替え、keyword、`scan_until`、`delimited`、入力の終わりの状態の正確な定義は、[字句解析の意味](semantics.ja.md)にあります。
2つが食い違うときは、[字句解析の意味](semantics.ja.md)が正しいものとします。

## 概要

LexerKitのlexerは `LexerKit.build` ブロック内で定義し、`compile` でコンパイルして使用します。

```ruby
require 'lexer_kit'

lexer = LexerKit.build do
  # ここにトークン定義を記述
  token :NUMBER, /[0-9]+/
  token :PLUS,   "+"
end.compile
```

## LexerKit.build

lexer定義のエントリポイントです。ブロック内でDSLメソッドを呼び出してトークンやモードを定義します。

```ruby
builder = LexerKit.build do
  # DSLメソッドの呼び出し
end
```

戻り値は `LexerKit::Builder` オブジェクトです。`compile` を呼ぶと `CompiledProgram` に変換されます。

## token

トークンを定義します。

```ruby
token :TOKEN_NAME, pattern, options
```

### 引数

| 引数 | 型 | 説明 |
|------|-----|------|
| name | Symbol / String | トークン名（大文字推奨）。String は Symbol に変換する |
| pattern | String / Regexp / RegexAstProvider互換オブジェクト | マッチパターン。空の String は `BuildError` |
| options | Hash | オプション（後述） |

### パターン

#### 文字列パターン

固定文字列に完全一致します。演算子や区切り文字向けです。

```ruby
token :ARROW,     "->"
token :LBRACE,    "{"
token :SEMICOLON, ";"
```

#### 正規表現パターン

正規表現にマッチします。可変長のテキスト向けです。内部でDFAにコンパイルされます。

```ruby
token :IDENT,  /[a-zA-Z_][a-zA-Z0-9_]*/
token :NUMBER, /[0-9]+(\.[0-9]+)?/
token :STRING, /"(?:[^"\\]|\\.)*"/
```

`LexerKit.utf8_range(...)` のようなパターン生成オブジェクトも指定できます。

### オプション

| オプション | 型 | 説明 |
|-----------|-----|------|
| `skip` | Boolean | `true` のとき、マッチしてもトークンを出力しない |
| `push` | Symbol | マッチ後に指定モードをスタックにプッシュ |
| `pop` | Boolean | `true` のとき、マッチ後に現在モードをポップ |
| `meta` | Hash | トークンに付与する任意のメタデータ（`Token#meta` で参照） |

```ruby
# スキップ
token :WS,      /[ \t]+/, skip: true
token :COMMENT,  /#[^\n]*/, skip: true

# モード遷移
token :DQUOTE, '"', push: :string

# メタデータ
token :IDENT, /[a-zA-Z_][a-zA-Z0-9_]*/, meta: { category: "identifier", color: "blue" }
```

`push` と `pop` は同時に指定できません。両方を指定すると `BuildError` になります。

`meta` は JSON として保存します。
そのため、保存して読み込んだ後は、キーが Symbol に、値は JSON の型（String、数値、真偽値、nil、Array、Hash）になります。
たとえば `{ kind: :ident }` は `{ kind: "ident" }` として読み込まれます。

### マッチング規則

- 最長一致: 複数パターンがマッチする場合、最も長くマッチするものが選ばれます
- 定義順優先: 同じ長さの場合、先に定義されたトークンが優先されます
- 長さ0の一致は候補になりません。空文字列にだけ一致するパターンや、何にも一致しないパターンは `BuildError` になります

正確な定義は[字句解析の意味](semantics.ja.md)の4.1節にあります。

```ruby
token :EQ,   "="    # 1文字
token :EQEQ, "=="   # 2文字 — "==" は EQEQ にマッチ（最長一致）
```

### 定義順のベストプラクティス

長さの違う一致は最長一致で決まるので、定義順は結果に影響しません。
同じ長さで一致するパターンどうしは、先に定義したほうが選ばれるので、定義順で結果が変わります。
たとえば下の例で `true` は、`TRUE` を `IDENT` より先に定義しているので `TRUE` になります。
順序を逆にすると `IDENT` になります。

```ruby
# 推奨
token :ARROW, "->"
token :MINUS, "-"

# リテラルキーワードは正規表現より先に
token :TRUE,  "true"
token :FALSE, "false"
token :IDENT, /[a-zA-Z_][a-zA-Z0-9_]*/
```

## keyword

識別子パターンの中からキーワード（予約語）を区別するために使用します。

```ruby
keyword :TOKEN_NAME, "keyword_string"
```

### 動作

1. 識別子パターン（`:IDENT` など）がテキストにマッチ
2. マッチしたテキストを、そのモードのキーワードと比べる
3. キーワードが見つかればキーワードトークンを出力
4. 見つからなければ識別子トークンを出力

```ruby
token :IDENT, /[a-zA-Z_][a-zA-Z0-9_]*/

keyword :IF,     "if"
keyword :ELSE,   "else"
keyword :WHILE,  "while"
```

入力 `if` → `:IF` トークン、入力 `iffy` → `:IDENT` トークンとなります。
正確な定義は[字句解析の意味](semantics.ja.md)の4.3節にあります。

### 注意事項

- `keyword` と `token :IDENT` の定義順は任意です（コンパイル時に解決されます）
- keyword は書いたモードに属し、そのモードの正規表現トークンにだけ効きます。`mode` の外に書いた keyword は `:default` に属します
- キーワード判定は、マッチした文字列全体がキーワード文字列とバイト列として等しいときに働きます。大文字小文字を区別します
- 次の keyword は `BuildError` になります。同じモードで同じ文字列を2度書いたもの、トークンと同じ名前のもの、空の文字列、同じモードのどの正規表現トークンも文字列全体に一致しないもの

## define_keywords

複数のキーワードを一括定義します。

```ruby
define_keywords :if, :else, :while, :for, :return
```

小文字シンボルから大文字トークン名を自動生成します。

| 呼び出し | 等価な keyword 呼び出し |
|----------|----------------------|
| `define_keywords :if` | `keyword :IF, "if"` |
| `define_keywords :else` | `keyword :ELSE, "else"` |

値は小文字に正規化されます。大文字のキーワード値が必要な場合は `keyword` を直接使用してください。

## mode

文脈依存のレキシングのためにモードを定義します。モードはスタックで管理され、`push` / `pop` で遷移します。

```ruby
mode :mode_name do
  # このモードで有効なトークン定義
end
```

### デフォルトモード

`mode` ブロックの外に定義されたトークンはデフォルトモード（`:default`）に属します。

同じ名前の `mode` をもう一度書くと、そのモードにトークンを追加します（`mode :default` も同じ）。
トークンを1つも持たないモードは `BuildError` になります。

### モードスタック

初期状態は `[default]` です。

```
初期:     [default]
push:str  [default, string]     # string モードに遷移
push:interp [default, string, interpolation]  # ネスト
pop       [default, string]     # interpolation を抜ける
pop       [default]             # string を抜ける
```

モードスタックが `[default]` だけのときに `pop: true` のトークンにマッチしても、スタックは変わらず、`:default` のまま続けます。
入力の終わりでスタックに残っているモードは、`stream` の `end_modes` で読めます。
正確な定義は[字句解析の意味](semantics.ja.md)の4.1節と5節にあります。

### 例: 文字列リテラル

```ruby
LexerKit.build do
  token :DQUOTE, '"', push: :string
  token :IDENT,  /[a-z]+/

  mode :string do
    token :STRING_CONTENT, /[^"\\]+/
    token :ESCAPE,         /\\./
    token :DQUOTE,         '"', pop: true
  end
end
```

### 例: ネストした補間

```ruby
LexerKit.build do
  token :DQUOTE, '"', push: :string

  mode :string do
    token :STRING_CONTENT, /[^"$\\]+/
    token :ESCAPE, /\\./
    token :DOLLAR_BRACE, "${", push: :interpolation
    token :DQUOTE, '"', pop: true
  end

  mode :interpolation do
    token :IDENT, /[a-z]+/
    token :DOT, "."
    token :RBRACE, "}", pop: true
  end
end
```

## scan_until

開始・終了デリミタで囲まれたテキストを1トークンとして取得します。内部の解析は行いません。ブロックコメントに最適です。

```ruby
scan_until :TOKEN_NAME, open: "開始", close: "終了", options
```

### 引数

| 引数 | 型 | 説明 |
|------|-----|------|
| name | Symbol | トークン名 |
| open | String | 開始デリミタ |
| close | String | 終了デリミタ |
| escape | String | 終了デリミタを無効化するエスケープ（省略可） |
| skip | Boolean | スキップするか（省略可） |

トークンは開始デリミタから終了デリミタまでで、両方のデリミタを含みます。中身が空でもトークンを出します。
`scan_until` もほかのトークンと同じく、トークン全体の長さで最長一致を競います。長さが同じなら先に定義したほうが選ばれます。

```ruby
# ブロックコメント /* ... */
scan_until :BLOCK_COMMENT, open: "/*", close: "*/", skip: true

# 文字列（\" は終端として扱わない）
scan_until :STRING, open: '"', close: '"', escape: '\\"'
```

`escape` は `close` より長く、`close` で始まるか終わる文字列でなければなりません。
`close` で終わる `escape`（`\"` など）は、その直前の文字と合わせて `close` を無効にします。
`close` で始まる `escape`（`''` など）は、`close` が続けて現れたものを1つのエスケープとして読み飛ばします。

終了デリミタが見つからない場合は EOF までを1トークンとして扱います。
そのときは `stream` の `unclosed` がそのトークンの名前を返します。

正確な定義は[字句解析の意味](semantics.ja.md)の4.1節と4.4節にあります。

## delimited

デリミタで区切られたテキストをスキャンし、デリミタ内部では別のトークン定義で解析します。テンプレートエンジンに最適です。

```ruby
delimited :TEXT_TOKEN, delimiter: "開始デリミタ", options do
  # 内部モードのトークン定義
  token :CLOSE, "閉じデリミタ", pop: true
end
```

### 引数

| 引数 | 型 | 説明 |
|------|-----|------|
| name | Symbol | テキスト部分のトークン名 |
| delimiter | String | テキスト部分を終了して内部モードに入るデリミタ |
| escape | String | `delimiter` を無効化するエスケープシーケンス（省略可） |
| skip | Boolean | テキスト部分（`name`）を出力しないか（省略可） |

### 動作

1. `delimiter` が見つかるまでテキストをスキャン（`name` トークン）
2. `delimiter` にマッチしたら、内部モードに遷移
3. 内部モード内で `pop: true` のトークンにマッチすると元のモードに戻る

ブロックは必須です。内部モードの名前は `名前_inner` で、同じ名前の `mode` を書くと `BuildError` になります。
`escape` は `delimiter` より長く、`delimiter` で始まるか終わる文字列でなければなりません。
正確な定義は[字句解析の意味](semantics.ja.md)の4.2節と4.4節にあります。

### 実装上の重要な制約

- `delimited` を定義したモードは「delimited専用モード」としてコンパイルされます。同じモードにほかの `token` や2つ目の `delimited` を定義すると、`BuildError` になります。
- `delimiter` が見つからない場合、テキストは EOF まで `name` トークンとして取得されます。

### 例: テンプレートエンジン

```ruby
LexerKit.build do
  delimited :TEXT, delimiter: "{{" do
    token :IDENT, /[a-zA-Z_]+/
    token :DOT,   "."
    token :CLOSE, "}}", pop: true
  end
end
```

入力 `Hello, {{user.name}}!` のトークン列:

```
TEXT   "Hello, "
IDENT  "user"
DOT    "."
IDENT  "name"
CLOSE  "}}"
TEXT   "!"
```

### エスケープ

`escape` を指定すると、デリミタ位置でのエスケープが可能です。テキスト内容は変換されず、エスケープ文字列がそのまま残ります。

```ruby
delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
  token :CLOSE, "]}", pop: true
end
```

## utf8_range

Unicode文字範囲にマッチするパターンを生成するヘルパーです。内部でUTF-8のバイトパターンを自動生成します。

```ruby
LexerKit.utf8_range(range, ...)
```

### 引数

1つ以上の `Range` を受け取ります。文字列またはコードポイント（整数）で指定します。

```ruby
# 文字で指定
LexerKit.utf8_range("ぁ".."ん")

# コードポイントで指定
LexerKit.utf8_range(0x4E00..0x9FFF)

# 複数範囲
LexerKit.utf8_range("ぁ".."ん", "ァ".."ヶ", 0x4E00..0x9FFF)
```

### 使い方

`token` のパターンとして渡します。

```ruby
LexerKit.build do
  token :HIRAGANA, LexerKit.utf8_range("ぁ".."ん")
  token :KATAKANA, LexerKit.utf8_range("ァ".."ヶ")
  token :CJK,      LexerKit.utf8_range(0x4E00..0x9FFF)
end
```

`utf8_range` は指定した範囲をそのまま扱います。`0x00..0x7F` のようなASCII範囲も指定できます。

## version

シリアライズ時のバージョン番号を設定します。

```ruby
LexerKit.build do
  version 2
  # ...
end
```

省略時のデフォルトは `1` です。
0 から 4,294,967,295 までの整数でなければ `BuildError` になります。

## 定義の上限

コンパイルした命令は、引数の一部を10ビットと14ビットの欄に詰めます。
このため、定義には次の上限があります。
上限を超える定義は、`compile` が `LexerKit::CompileError` を発生させます。
本体の欄に収まらない値（65,535 バイトを超える名前、65,535 を超える DFA の状態の数など）も同じです。

| 上限 | 値 |
|------|----|
| keyword を除くトークンの数 | 1,016 |
| 1つのモードのトークンの数 | 1,024 |
| 異なる正規表現の数 | 1,024 |
| 命令の数（目安） | 約16,000 |

命令の数は、モードとトークンの数に比例して増えます。
詳しくは、IR仕様書（`docs/ir-spec.ja.md`）の3.1.1節を参照してください。

## エラートークン

LexerKitはどのパターンにもマッチしない入力文字を自動的に `:INVALID` トークンとして出力します。`:INVALID` はユーザーが定義できない予約トークンです。

不正な文字は1バイトずつ `:INVALID` トークンとして回復処理されます。
多バイト文字の途中で区切られた `:INVALID` の `text` は、入力のエンコーディングとして正しくない String になります（[字句解析の意味](semantics.ja.md)の4.1節と7節）。

## 正規表現リファレンス

`token` の正規表現パターンで使用できる構文の一覧です。LexerKitは正規表現をDFA（決定性有限オートマトン）にコンパイルするため、バックトラックを必要とする機能は使用できません。

### サポートされる構文

| 構文 | 説明 | 例 |
|------|------|-----|
| リテラル | そのままの文字にマッチ | `abc` |
| `.` | 改行以外の任意の1バイト | `a.c` |
| `[abc]` | 文字クラス（いずれか1文字） | `[aeiou]` |
| `[a-z]` | 範囲指定 | `[0-9A-Fa-f]` |
| `[^abc]` | 否定文字クラス（いずれでもない1バイト） | `[^"\\]` |
| `[\d\w\s]` | 文字クラスの中の `\d` `\w` `\s` | `[\d.]+` |
| `\d` `\D` | 数字 / 非数字 | `\d+` |
| `\w` `\W` | 単語文字 / 非単語文字 | `\w+` |
| `\s` `\S` | 空白 / 非空白 | `\s*` |
| `\n` `\r` `\t` | 改行、復帰、タブ | `\r?\n` |
| `\v` `\f` `\0` | 垂直タブ、フォームフィード、NUL | `[\v\f]` |
| `*` | 0回以上の繰り返し | `a*` |
| `+` | 1回以上の繰り返し | `a+` |
| `?` | 0回または1回 | `a?` |
| `{n}` `{n,}` `{n,m}` | 回数指定 | `a{2,4}` |
| `|` | 選択（いずれか） | `cat|dog` |
| `(...)` | グループ化 | `(ab)+` |
| `(?:...)` | 非キャプチャグループ | `(?:ab)+` |
| `\\` | 記号のエスケープ | `\.` `\\` |
| `\xHH` | 16進エスケープ | `\x41` (= "A") |
| `\uHHHH` | Unicodeエスケープ | `\u3042` (= "あ") |
| `/pattern/i` | 大文字小文字を無視（ASCII文字のみ） | `/select/i` |

`.` と否定文字クラスは1バイトにマッチします。マルチバイト文字を1文字として扱うには `utf8_range` を使ってください。
`\d` `\w` `\s` は ASCII の文字だけを含みます。
文字クラスの中では `\b` もバックスペース文字（`0x08`）として使えます。

### 非対応の構文

次の構文は、`compile` が `LexerKit::ParseError` を発生させます。
英字と数字のエスケープは、上の表にあるものだけを受け付けます。

| 機能 | 理由 |
|------|------|
| `\A` `\z` `\Z` | アンカー未対応 |
| `^` `$` | アンカー未対応（トークンは前のトークンの終わりから照合するため、行のアンカーに意味がない） |
| `\b`（文字クラス外） `\B` | 単語境界・非単語境界（照合位置の前のバイトにも依存するため書けない。文字クラス内の `\b` はバックスペース） |
| `(?=...)` `(?!...)` | 先読み — バックトラックが必要 |
| `(?<=...)` `(?<!...)` | 後読み — バックトラックが必要 |
| `\1` `\2` | 後方参照 — バックトラックが必要 |
| `(?i)` | インラインフラグ — `/pattern/i` を使用 |
| `\p{L}` `\P{L}` | Unicodeプロパティ |
| `[[:alpha:]]` | POSIX文字クラス |
| `[a[b]]` `[a&&b]` | 入れ子の文字クラス、文字クラスの積 |
| `[\D]` `[\W]` `[\S]` | 文字クラスの中の否定のクラス |
| `\h` など | 上の表にない英字のエスケープ |
| `/pattern/x` `/pattern/m` | `i` 以外のフラグ |
| `(?P<name>...)` | 名前付きキャプチャグループ |
| `{}` `{,}` | 回数がない（Ruby では文字の並びとして読まれる） |

注意: `\b` は文字クラスの中でのみバックスペース文字（`0x08`）として扱われます。文字クラス外の `\b` は単語境界であり、`LexerKit::ParseError` になります。

非貪欲量指定子（`*?`、`+?`、`??`）は受け付けますが、トークンは常に最長一致で決まるため、貪欲な量指定子と同じ動作になります。

### よくある書き換えパターン

- 非貪欲 → 文字クラスで除外

```ruby
# NG: /".*?"/
# OK:
token :STRING, /"[^"]*"/
# エスケープ対応:
token :STRING, /"(?:[^"\\]|\\.)*"/
```

- 単語境界 → keyword

```ruby
# NG: /\bif\b/
# OK:
token :IDENT, /[a-zA-Z_][a-zA-Z0-9_]*/
keyword :IF, "if"
```

- 後方参照 → 別トークン

```ruby
# NG: /(['"]).*?\1/
# OK:
token :SINGLE_STRING, /'[^']*'/
token :DOUBLE_STRING, /"[^"]*"/
```

## `scan_until` / `delimited` / `mode` の使い分け

| 機能 | 用途 | 内部解析 | 典型例 |
|------|------|---------|--------|
| `scan_until` | 区切りまで一括取得 | なし | ブロックコメント |
| `delimited` | 区切り＋内部解析（モード単位） | あり | テンプレート補間 |
| `mode` | 詳細な字句解析 | あり | 文字列リテラル |

## CompiledProgram

`builder.compile` が返すコンパイル済みlexerオブジェクトです。

注意: `stream` / `tokenize` / `lowlevel_each` はネイティブ拡張（Rust）がロードされている必要があります。未ロード時は `LexerKit::NativeExtensionError` が発生し、メッセージにロードできなかった理由が入ります。

### トークン情報

```ruby
lexer = builder.compile

lexer.tokens          # => [:NUMBER, :PLUS, :MINUS, ...]  トークン名一覧
lexer.token_name(8)   # => :NUMBER  ID → 名前（ユーザー定義は8番から）
lexer.token_id(:PLUS) # => 9        名前 → ID
lexer.token_meta_for(8) # => { category: "identifier" }  メタデータ（なければ {}）
lexer.version         # => 1        バージョン
```

### stream — ストリーミング実行

`Runner` オブジェクトを返し、イテレータ形式でトークンを1つずつ処理します。Tokenオブジェクトを生成しないため高速です。

```ruby
stream = lexer.stream(input)
until stream.eof?
  name = stream.token_name
  text = stream.text
  stream.advance
end
```

`Runner` のメソッド:

| メソッド | 戻り値 | 説明 |
|---------|--------|------|
| `eof?` | Boolean | 終端に達したか |
| `advance` | — | 次のトークンに進む |
| `token_id` | Integer / nil | トークンID（終端では `nil`） |
| `token_name` | Symbol / nil | トークン名 |
| `text` | String / nil | マッチしたテキスト（入力のエンコーディングのまま切り出す） |
| `start` | Integer / nil | 開始バイトオフセット |
| `len` | Integer / nil | バイト長 |
| `error?` | Boolean | エラートークンか |
| `make_token` | Token | Tokenオブジェクト生成 |
| `line_col` | Array / nil | 現在のトークンの開始位置の `[行番号, 列番号]`（1始まり、終端では `nil`） |
| `line_col_at(offset)` | Array | バイト位置 `offset`（`0` から入力のバイト長まで）の `[行番号, 列番号]` |
| `column` | Symbol | 列の単位（`:byte` か `:char`） |
| `peek_token_id(n=1)` | Integer / nil | `n` 個先のトークンID（`0` は現在） |
| `peek_token_name(n=1)` | Symbol / nil | `n` 個先のトークン名 |
| `peek_start(n=1)` | Integer / nil | `n` 個先の開始バイトオフセット |
| `peek_len(n=1)` | Integer / nil | `n` 個先のバイト長 |
| `peek_text(n=1)` | String / nil | `n` 個先のテキスト |
| `end_modes` | Array<Symbol> | 入力の終わりで push されたまま残っているモード（下から順、`default` を除く） |
| `unclosed` | Symbol / nil | 閉じ区切りの前に入力が終わった `scan_until` の名前 |

`start` と `len` はバイト位置です。マルチバイト文字を含む入力では `input.byteslice(start, len)` を使ってください。
`peek_*` の `n` は `0` 以上で、負数を渡すと `ArgumentError` になります。

`line_col` と `line_col_at` の行は、LF（`\n`）で区切ります。CRLF の CR は、それが終える行の最後の文字です。
列は、行の始まりからの数で、単位は `stream` の `column:` で選びます。

```ruby
stream = lexer.stream(input)                 # 列はバイト（既定）
stream = lexer.stream(input, column: :char)  # 列は UTF-8 の文字
```

- `:byte`：バイト位置 `o` の列は、`o - 行の始まり + 1` です。
- `:char`：行の始まりから `o` の前までの、UTF-8 の継続バイト（`0x80`〜`0xBF`）でないバイトの数に 1 を足したものです。正しい UTF-8 の、文字の境目では、行の始まりから数えた文字数に 1 を足したものになります。入力のエンコーディングは UTF-8 か US-ASCII に限り、ほかでは `ArgumentError` になります。

`line_col_at(input.bytesize)` は、入力の終わり（最後の文字の後ろ）の位置です。
範囲の外のオフセットは `IndexError` になります。
`make_token` の `Token#line`、`#col`（と診断）の列は、`column:` によらずバイトです。

`stream` は、凍結していない入力を複製して持ちます。
作った後に呼び出し元が入力の String を書き換えても、ストリームのトークンとテキストは変わりません。

### オンデマンドToken API

エラー処理時のみTokenオブジェクトを生成するパターンです。正常時はゼロオーバーヘッドです。

```ruby
stream = lexer.stream(input)
until stream.eof?
  if stream.error?
    token = stream.make_token
    puts token.render_diagnostic("予期しない文字です")
  end
  stream.advance
end
```

### tokenize — バッチ実行

`Token` オブジェクトの配列を返します。デバッグや小規模データ向けです。

```ruby
tokens = lexer.tokenize(input)
tokens = lexer.tokenize(input, filename: "source.txt")  # ファイル名付き
```

`Token` のメソッド:

| メソッド | 戻り値 | 説明 |
|---------|--------|------|
| `id` | Integer | トークンID |
| `name` | Symbol | トークン名 |
| `meta` | Hash | DSLで `meta:` 指定したメタデータ |
| `text` | String | マッチしたテキスト |
| `start` | Integer | 開始バイトオフセット |
| `len` | Integer | バイト長 |
| `line` | Integer | 行番号（1始まり） |
| `col` | Integer | 列番号（1始まり） |
| `error?` | Boolean | エラートークンか |
| `render_diagnostic(msg)` | String | エラー診断メッセージ |
| `to_diagnostic(msg, opts)` | Diagnostic | 詳細な診断オブジェクト |

### lowlevel_each — トークンIDと位置だけを受け取る

ブロックに、トークンごとに `token_id, start, len` の3つの整数を渡します。
`Token` も `Runner` も作らないので、速い方法です。
すべてのトークンを読むなら、ブロックを呼ばない `lowlevel_all` のほうが速く済みます。

```ruby
lexer.lowlevel_each(input) do |token_id, start, len|
  text = input.byteslice(start, len)
end

lexer.lowlevel_each(input).to_a  # ブロックなしでは Enumerator を返す
```

すべてのトークンを集め終えてから、ブロックを呼びます。
そのため、ブロックの中で同じ lexer を使って字句解析をしてもかまいません。

### lowlevel_all — すべてのトークンを1つの配列で受け取る

すべてのトークンを、`[token_id, start, len, token_id, start, len, ...]` という整数の平らな配列で返します。
`start` と `len` はバイト単位です。
ネイティブ拡張の呼び出しは1回で、配列のほかにオブジェクトを作らないので、すべてのトークンを読むときはもっとも速い方法です。

```ruby
flat = lexer.lowlevel_all(input)
names = lexer.token_names
i = 0
while i < flat.size
  name = names[flat[i]]
  text = input.byteslice(flat[i + 1], flat[i + 2])
  i += 3
end
```

行と列が要るときは、そのトークンの `start` から、必要になったときに `Core::Source#line_col` で求めてください（列はバイトです）。
`stream` の `line_col_at` でも求められますが、`stream` は入力をもう一度字句解析します。

### stream と tokenize の選択

| | stream | tokenize |
|--|--------|----------|
| Token生成 | 明示的に `make_token` 時のみ | 全トークン |
| 用途 | パフォーマンス重視、大量データ | 便利さ重視、デバッグ |

### 実行時のエラーと制限

- 入力は String に限ります。`to_str` に応答するだけのオブジェクトは `TypeError` になります。
- モードスタックの深さは64までです。`pop` で戻らないまま65回目の `push` をすると `LexerKit::VMError` になり、トークンは返りません。入力を消費しないまま命令を実行し続けたときなど、VM が異常に止まったときも同じです。
- 64 KiB 以上の入力は、複製したうえで GVL を手放して字句解析します。そのあいだ、ほかの Ruby のスレッドは動けます。
- 拡張の中の panic は `LexerKit::InternalError` になります。拡張の不具合を表すので `Exception` の子にしてあり、`rescue => e` では捕まりません。

## シリアライズ

コンパイル済みlexerをファイルに保存・読み込みできます。DSLコンパイルの100〜200倍高速に読み込めます。

### 保存

```ruby
lexer = builder.compile

# Ruby API
LexerKit::Format::LKT1.save(lexer, path: "lexer.lkt1")
LexerKit::Format::LKB1.save(lexer, path: "lexer.lkb1")
```

```bash
# CLI
lexer_kit compile lexer_dsl.rb -o lexer.lkt1
```

### 読み込み

```ruby
# ファイルパスを指定
lexer = LexerKit.load_lexer("lexer.lkt1")

# ファイル位置を基準（gem/ライブラリでの推奨方法）
lexer = LexerKit.load_lexer(File.expand_path("data/lexer.lkt1", __dir__))
```

### 推奨パターン

```ruby
module MyLanguage
  def self.lexer
    @lexer ||= LexerKit.load_lexer(File.expand_path("data/lexer.lkt1", __dir__))
  end
end
```
