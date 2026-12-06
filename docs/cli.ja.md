# LexerKit CLI リファレンス

LexerKitのCLIは、DSLのコンパイル、入力のトークン化、内部状態の確認を行うためのツールです。

## インストール

```bash
gem install lexer_kit
```

または Bundler:

```bash
bundle add lexer_kit
```

## 基本的な使い方

```bash
lexer_kit <command> [options] [arguments]
```

### ヘルプとバージョン

```bash
lexer_kit --help
lexer_kit -h

lexer_kit --version
lexer_kit -v
```

## 入力ファイル形式

| 拡張子 | 用途 |
|--------|------|
| `.rb` | DSLファイル（`compile` の入力） |
| `.lkt1` | コンパイル済みJSONコンテナ（`lex`/`info`/`disasm`/`visualize` の入力） |
| `.lkb1` | コンパイル済みバイナリコンテナ（`lex`/`info`/`disasm`/`visualize` の入力） |

## コマンド一覧

### compile - DSLをコンパイル

`.rb` DSLを `.lkt1` または `.lkb1` に変換します。

```bash
# デフォルト出力: <input>.lkt1
lexer_kit compile my_lexer.rb

# 出力形式を拡張子で指定
lexer_kit compile my_lexer.rb -o my_lexer.lkt1
lexer_kit compile my_lexer.rb -o my_lexer.lkb1

# 競合チェックのみ（ファイル出力なし）
lexer_kit compile my_lexer.rb --dry-run

# 競合警告を表示しながらコンパイル
lexer_kit compile my_lexer.rb --verbose
```

注意:
- 競合警告は `--verbose` または `--dry-run` 時に表示されます。
- 省略時の出力先は、入力が `.rb` で終わるときは拡張子を `.lkt1` に替えた名前、それ以外は入力の名前に `.lkt1` を付けた名前です。
- 出力先が入力と同じファイルのときは、書き込まずにエラーで終了します。

オプション:

| オプション | 説明 |
|------------|------|
| `-o, --output FILE` | 出力ファイル（省略時: `<input>.rb` なら `<input>.lkt1`） |
| `--verbose` | 競合警告を表示 |
| `-n, --dry-run` | 競合チェックのみ実行 |
| `-h, --help` | ヘルプ表示 |

### lex - 入力をトークン化

コンパイル済み lexer（`.lkt1` / `.lkb1`）で入力をトークン化します。

```bash
# ファイル入力
lexer_kit lex my_lexer.lkt1 input.txt
lexer_kit lex my_lexer.lkb1 input.txt

# 標準入力
cat input.txt | lexer_kit lex my_lexer.lkt1

# 出力形式
lexer_kit lex my_lexer.lkt1 input.txt -f table
lexer_kit lex my_lexer.lkt1 input.txt -f json
lexer_kit lex my_lexer.lkt1 input.txt -f simple
```

オプション:

| オプション | 説明 |
|------------|------|
| `-f, --format FORMAT` | `table`（デフォルト）, `json`, `simple` |
| `--no-color` | テーブル出力のカラーを無効化 |
| `-h, --help` | ヘルプ表示 |

入力はバイト列として読みます。位置（`start`、`len`）はバイト単位です。
トークンが複数バイトの文字の途中で切れるときは、表示するテキストの壊れたバイトを `U+FFFD` に置き換えます。

### info - lexer情報を表示

コンパイル済み lexer の概要を表示します。

```bash
lexer_kit info my_lexer.lkt1
lexer_kit info my_lexer.lkb1
```

オプション:

| オプション | 説明 |
|------------|------|
| `-h, --help` | ヘルプ表示 |

### disasm - 命令を逆アセンブル

コンパイル済み lexer の命令列やテーブル情報を表示します。

```bash
# 全体の逆アセンブル
lexer_kit disasm my_lexer.lkt1

# 個別テーブル表示
lexer_kit disasm my_lexer.lkt1 --dfa 0
lexer_kit disasm my_lexer.lkt1 --jump 0
lexer_kit disasm my_lexer.lkt1 --keyword 0
```

オプション:

| オプション | 説明 |
|------------|------|
| `--dfa INDEX` | DFAテーブルを表示 |
| `--jump INDEX` | Jumpテーブルを表示 |
| `--keyword INDEX` | Keywordテーブルを表示 |
| `-h, --help` | ヘルプ表示 |

### visualize - DFAをGraphviz形式で出力

DFAをDOT形式で出力し、`dot` コマンドで可視化できます。

```bash
# 標準出力へDOTを出す
lexer_kit visualize my_lexer.lkt1

# DFA indexを指定
lexer_kit visualize my_lexer.lkt1 --dfa 1

# ファイル出力
lexer_kit visualize my_lexer.lkt1 -o dfa.dot
dot -Tpng dfa.dot -o dfa.png
```

オプション:

| オプション | 説明 |
|------------|------|
| `--dfa INDEX` | 出力するDFAテーブル番号（デフォルト: 0） |
| `-o, --output FILE` | DOT出力先（省略時: stdout） |
| `-h, --help` | ヘルプ表示 |

## 使用例

### 開発中に競合だけ確認する

```bash
lexer_kit compile my_language.rb --dry-run
```

### デバッグ用に逆アセンブルする

```bash
lexer_kit compile my_language.rb -o my_language.lkt1
lexer_kit disasm my_language.lkt1
```

### トークン化結果をJSONで確認する

```bash
lexer_kit lex my_language.lkt1 sample.txt -f json | jq .
```

## 終了コード

`lexer_kit` は成功時 `0`、エラー時 `1` で終了します。

## トラブルシューティング

### "DSL file must return LexerKit::Builder instance"

DSLファイルの評価結果が `LexerKit::Builder` ではありません。ファイル末尾が `LexerKit.build do ... end` を返す形になっているか確認してください。

### "Expected .lkt1 or .lkb1 file"

`lex` / `info` / `disasm` / `visualize` にはコンパイル済みファイル（`.lkt1` / `.lkb1`）を指定してください。

### "File not found" / "Lexer not found"

指定したパスが存在しません。実行ディレクトリからの相対パスになっているか確認してください。
