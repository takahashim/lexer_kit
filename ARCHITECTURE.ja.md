# LexerKit Architecture

## 設計ポリシー

### ホットパスはRust内で完結

lex処理中にRubyの配列、Hash、Regexpを作らず、参照もしない。
VMはRubyのコードを実行しない。

### LowLevel APIではトークンは参照で返す

文字列オブジェクトを生成せず、`(token_id, start, len)` の3値で返す。

### 主要APIはstream

基本は `stream` を使い、必要なら `lowlevel_each` を使う。
`stream` はRust側でトークン列をまとめて作成し、Ruby側ではストリームとして参照する。
先読み（peek）もRust側のバッファを参照するため、Ruby側ではトークン配列を保持しない。

### バイトオフセットを真の値とする

Spanはbyte offsetで表現する。
line/columnは派生情報とする。

### compileとlexを完全分離

- compile: Ruby DSL → IR（命令列 + DFAテーブル + ジャンプテーブル + キーワードテーブル + 定数プール）→ プログラムバイナリ
- lex: プログラムバイナリを復号したプログラムを解釈実行するのみ

## アーキテクチャ概要

```
+---------------------------------------------------------+
|                      Ruby DSL                           |
|  (token定義、delimited定義、モード切替など)             |
+---------------------------------------------------------+
                           |
                           V compile (lib/lexer_kit/builder/compiler.rb)
+---------------------------------------------------------+
|                   CompiledProgram (Ruby)                |
|  命令列(IR)、DFAテーブル、ジャンプテーブル、            |
|  キーワードテーブル、定数プール                         |
+---------------------------------------------------------+
                           |
                           V IR::Serializer (プログラムバイナリ)
+---------------------------------------------------------+
|        Ruby拡張 ext/lexer_kit_rust (Nupur)              |
|  - バイナリを復号し RustHandle として保持               |
|  - tokenize / lowlevel_each / stream の入口             |
+---------------------------------------------------------+
                           |
                           V
+---------------------------------------------------------+
|       実行エンジン crates/lexer_kit_core (Rubyに非依存) |
|  - プログラムバイナリの復号 (format.rs)                 |
|  - 命令実行ループ (vm.rs, opcodes.rs)                   |
|  - memchr探索（デリミタ検索）、DFA遷移、Trie            |
|  - トークンバッファ (token_buffer.rs)                   |
+---------------------------------------------------------+
```

## Ruby拡張との境界

VMはRubyに依存しないcrate `crates/lexer_kit_core` にある。
Ruby拡張 `ext/lexer_kit_rust` はNupur（Rubyのバインディング層を `vendor/nupur` にコピーしたもの）で書かれ、`lexer_kit_core` を呼ぶ。

### 入口

| API | 拡張の動作 |
|-----|-----------|
| `tokenize` | 全トークンを1本の平坦なArray `[token_id, start, len, ...]` で返す。Ruby側がこれから `Core::Token` を作る |
| `lowlevel_each` | 全トークンを先に集め、その後で `token_id, start, len` をyieldする。ブロックなしではEnumeratorを返す |
| `lowlevel_all` | 全トークンを1本の平坦なArray `[token_id, start, len, ...]` で返す（`tokenize` と同じネイティブ呼び出し） |
| `stream` | トークンバッファの上に `LexStream` を作る。凍結されていない入力はコピーして保持する |

64 KiB以上の入力はコピーしてから、GVLを解放してlexする。

### エラー

- VMのエラー（モードスタックの深さ64を超えた、入力を消費せずに10,000命令を実行した、同じ位置で終わるトークンが100個続いた、未知のオペコード、範囲外のジャンプ）は `LexerKit::VMError` になり、トークンは返さない
- 不正なプログラムバイナリは `LexerKit::InvalidBinaryError` になる
- 拡張内のpanicは `LexerKit::InternalError`（`Exception` の子）になる

### 禁止事項

| 禁止事項 | 理由 |
|----------|------|
| 遷移表をRuby配列で保持 | GC圧力とアクセス速度 |
| lex中にRuby配列/Hashを参照 | ホットパス性能 |
| lex中にRegexpを呼び出し | ホットパス性能 |
| トークン列をオブジェクトとして構築 | メモリ割り当て回避 |

NOTE: tokenizeは便利メソッドとしてRuby側で `Core::Token` を作るが、低レベルでは配列やオブジェクトの生成を避ける。

### 実装指針

- 復号したプログラムは `LexerKit::IR::RustHandle` として、`CompiledProgram` の隠しインスタンス変数に保持する
- Ruby側の `CompiledProgram` は定義情報とハンドルを持つ
- テーブルと実行状態はRust側のメモリに置く

## 関連ドキュメント

- [IR仕様](docs/ir-spec.ja.md) - 命令セット、実行モデル、シリアライズフォーマット
- [Rust実装仕様](docs/internals/rust-implementation.ja.md) - `lexer_kit_core` とRuby拡張
