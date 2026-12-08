# LexerKit IR仕様書

Version: 1.0

本ドキュメントは、LexerKit中間表現（IR）の正式仕様を提供します。言語に依存せずlexerエンジンの実装を可能にするためのものです。

## 目次

1. [概要](#1-概要)
2. [アーキテクチャ](#2-アーキテクチャ)
3. [命令セット](#3-命令セット)
4. [データ構造](#4-データ構造)
5. [バイナリフォーマット](#5-バイナリフォーマット)
6. [実行モデル](#6-実行モデル)
7. [シリアライズフォーマット](#7-シリアライズフォーマット)
8. [検証している範囲](#8-検証している範囲)

---

## 1. 概要

LexerKitはlexer定義をバイトコードベースのIRにコンパイルし、仮想マシンで実行します。

IRの設計目標は以下のとおりです。

- ゼロアロケーション: トークンは `(token_id, start, length)` のタプルで返却
- 決定的実行: DFAベースのマッチングでバックトラックなし
- 移植性: バイナリフォーマットは任意の互換ランタイムでロード可能

字句解析の意味（どの入力からどのトークンの列が出るか）は、[字句解析の意味](semantics.ja.md)が定める。
この文書は、その意味を実現するプログラムの形と VM の動作を定める。
2つが食い違うときは、[字句解析の意味](semantics.ja.md)が正しいものとする。

### 1.1 設計原則

1. ホットパスはネイティブ内で実現可能: lex中にRubyオブジェクトを生成しない
2. バイトオフセットで位置指定: 全ての位置は文字オフセットではなくバイトオフセット
3. 関心の分離: コンパイルと実行は完全に別フェーズ

### 1.2 トークンID予約

トークンIDは16ビット符号なし整数で、以下のように予約されています。

| ID範囲 | 名前 | 説明 |
|--------|------|------|
| 0 | RESERVED | 内部センチネル（発行されない） |
| 1 | INVALID | エラートークン（マッチしない入力） |
| 2-7 | RESERVED | 将来のために予約 |
| 8以上 | ユーザートークン | ユーザー定義トークン |

VMは有効なIDのトークンのみを発行します。

- `INVALID_TOKEN_ID`（1）: エラートークン用
- ユーザートークン（8以上）

センチネル/予約ID（0, 2-7）または長さ0のトークンはランタイムでサイレントスキップされます。

---

## 2. アーキテクチャ

CompiledProgramは以下の図のように構成されています。

```
+-----------------------------------------------------------+
|                    CompiledProgram                        |
+-----------------------------------------------------------+
| +-------------+  +-------------+  +---------------------+ |
| |   命令列    |  | DFAテーブル |  |     定数プール      | |
| | (bytecode)  |  |(byte class) |  |  (文字列リテラル)   | |
| +-------------+  +-------------+  +---------------------+ |
| +-------------+  +-------------+  +---------------------+ |
| |ジャンプテーブル| | キーワード |  |   トークン名        | |
| |(byte dispatch)| |  テーブル   |  |   モード名          | |
| +-------------+  +-------------+  +---------------------+ |
+-----------------------------------------------------------+
```

---

## 3. 命令セット

各命令は4バイトです。1バイトのオペコード + 3バイトの引数（ビッグエンディアン、符号なし）で構成されます。

### 3.1 命令エンコーディング

```
+--------+--------+--------+--------+
| opcode |  arg   |  arg   |  arg   |
| (u8)   | (u8)   | (u8)   | (u8)   |
+--------+--------+--------+--------+
          +------------------------+
            24ビット引数（ビッグエンディアン）
```

### 3.1.1 分割引数エンコード

一部の命令は24ビット引数を2つの符号なしフィールドに分割します。

- 10+14分割: 上位10ビット（0-1023）、下位14ビット（0-16383）。
  使用命令: `DFA_RUN_IF_MATCH`, `MATCH_LITERAL_OR_JUMP`, `SET_MATCH`, `EMIT_AND_JUMP`, `LITERAL_TRIE_COMMIT`, `SCAN_UNTIL_UNCLOSED`.
- 8+8分割: 上位8ビット（min byte）、下位8ビット（max byte）。
  使用命令: `MATCH_RANGE`（`arg = (min << 8) | max`）。

コンパイラは、値が欄に収まらないとき `LexerKit::CompileError` を発生させます（上位のビットを落として別のプログラムにすることはしません）。
10+14分割の欄から、字句解析器の定義に次の上限が生じます。

| 欄 | 上限 | 定義への影響 |
|----|------|-------------|
| `EMIT_AND_JUMP`、`SCAN_UNTIL_UNCLOSED` のトークンID（上位10ビット） | 1023 | ユーザーのトークンIDは8から定義順に付くので、keyword を除くトークンは1016個まで |
| `SCAN_UNTIL_UNCLOSED` の定数ID（下位14ビット） | 16383 | scan_until の設定は、先頭から16,384個の定数に収まらなければならない |
| `DFA_RUN_IF_MATCH` のDFAテーブルID（上位10ビット） | 1023 | 異なる正規表現は1024個まで |
| `MATCH_LITERAL_OR_JUMP`、`LITERAL_TRIE_COMMIT` の定数ID（上位10ビット） | 1023 | 定数は1024個まで |
| `SET_MATCH` の定義順（上位10ビット） | 1023 | 1つのモードのトークンは1024個まで |
| ジャンプ先（下位14ビット） | 16383 | 命令列は約16,000命令まで |

### 3.2 オペコードリファレンス

#### DFA操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `DFA_RUN` | `0x01` | table_id | DFAテーブルを現在位置から実行。マッチ結果を設定。 |
| `DFA_RUN_IF_MATCH` | `0x02` | (dfa_id << 14) \| fail_target | 失敗時ジャンプ先埋め込み型DFA実行。 |

`DFA_RUN`: 現在位置からDFAを実行。成功時は位置をマッチ終端に進め`failed = false`と`last_match_len`を設定。失敗時は位置を変更せず`failed = true`と`last_match_len = 0`を設定。開始状態が受理ならゼロ長マッチを許可する。

`DFA_RUN_IF_MATCH`: 単一候補の正規表現トークン用の最適化命令。引数にDFAテーブルID（10bit、最大1024）と失敗時ジャンプ先オフセット（14bit、最大16384）をエンコード。成功時は位置を進めて次の命令へ（`pc++`）。失敗時は直接`fail_target`へジャンプ。開始状態が受理ならゼロ長マッチを許可する。

#### リテラル/デリミタ操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `SCAN_UNTIL` | `0x10` | const_id | デリミタが見つかるまでスキャン |
| `MATCH_LITERAL` | `0x12` | const_id | 現在位置で固定文字列をマッチ |
| `SCAN_UNTIL_ESCAPE` | `0x13` | config_id | エスケープを考慮してデリミタまでスキャン |
| `MATCH_RANGE` | `0x14` | (min << 8) \| max | 範囲内の1バイトをマッチ |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | (const_id << 14) \| fail_target | 失敗時ジャンプ先埋め込み型リテラルマッチ |
| `SCAN_UNTIL_MATCH` | `0x17` | config_id | scan_until の候補。開き区切りから、閉じ区切りの後か EOF まで |
| `SCAN_UNTIL_UNCLOSED` | `0x18` | (token_id << 14) \| config_id | 選んだ scan_until が閉じていなければ記録する |

`SCAN_UNTIL`: デリミタ文字列（定数プールから取得）が見つかるまで入力をスキャン。デリミタ直前まで位置を進める。デリミタが見つからない場合はEOFまで進む。

`MATCH_LITERAL`: 現在位置でリテラル文字列のマッチを試行。結果に応じて`failed`と`last_match_len`を設定。

`SCAN_UNTIL_ESCAPE`: エスケープシーケンスを考慮して終端デリミタまでスキャン。定数プールの設定は4.5節を参照。

`MATCH_RANGE`: 指定範囲内の1バイトをマッチ。結果に応じて`failed`と`last_match_len`を設定。`arg = (min_byte << 8) | max_byte`。任意のバイトをマッチする場合: `arg = 0x00FF`。

`MATCH_LITERAL_OR_JUMP`: 単一候補リテラル用の最適化命令。引数に定数ID（10bit、最大1024）と失敗時ジャンプ先（14bit、最大16384）をエンコード。成功時は位置を進めて次の命令へ、失敗時は`fail_target`へ直接ジャンプ。

`SCAN_UNTIL_MATCH`: scan_until の規則を、`DFA_RUN` と同じく最長一致の候補にする。
定数プールの設定は `[u16 open_len][u16 close_len][u16 escape_len][open][close][escape]` である。
現在位置で開き区切りが一致すれば、その後から閉じ区切りを探し（`SCAN_UNTIL_ESCAPE` と同じエスケープの規則）、閉じ区切りの後まで、見つからなければ EOF まで位置を進め、`last_match_len` をその長さにする。
開き区切りが一致しなければ `failed` を立て、`last_match_len` を0にする。
続く `SET_MATCH` が候補として登録する。

`SCAN_UNTIL_UNCLOSED`: scan_until の規則が選ばれた後に実行する。
位置が EOF で、`mark` から始まるトークンの閉じ区切りが見つかっていなければ、token_id を閉じていない scan_until として記録する。
記録は、字句解析の結果の一部として `stream` から読める。

#### 制御フロー操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `SWITCH_BYTE` | `0x20` | table_id | 次のバイトに基づいて分岐 |
| `JUMP` | `0x21` | offset | 無条件ジャンプ |
| `JUMP_IF_EOF` | `0x24` | offset | 入力終端の場合ジャンプ |

`SWITCH_BYTE`: 位置を進めずに次のバイトを読み取り、ジャンプテーブルを検索して対応するオフセットにジャンプ。バイトがテーブルにない場合はデフォルトオフセットにジャンプ。

#### モード操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `PUSH_MODE` | `0x30` | mode_id | モードをスタックにプッシュ |
| `POP_MODE` | `0x31` | - | スタックに要素があればポップし、現在モードの開始位置にジャンプ |

モードスタック: 深さは64。`PUSH_MODE` は、`POP_MODE` で戻らないまま64回まで重ねられ、65回目は実行時エラーとする。アンダーフローは no-op（モード不変）。

#### トークン操作 (Emit / Match 処理)

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `EMIT` | `0x40` | token_id | マーク位置から現在位置までのトークンを発行 |
| `EMIT_SKIP` | `0x41` | - | 発行せずに進める（スキップ） |
| `EMIT_ERROR` | `0x42` | token_id | エラートークンを発行（保留トークンがあればそれを優先） |
| `MARK` | `0x43` | - | 現在位置をトークン開始としてマーク |
| `EMIT_AND_JUMP` | `0x44` | (token_id << 14) \| jump_target | トークン発行＋ジャンプを1命令に統合 |
| `KEYWORD_LOOKUP` | `0x45` | table_id | マッチしたテキストをキーワードテーブルで検索 |
| `LITERAL_TRIE_RUN` | `0x46` | const_id | リテラルTrieを実行 |
| `CLEAR_BEST` | `0x49` | - | 最良マッチの追跡をリセット |
| `COMMIT_BEST` | `0x4C` | offset | 最良マッチにジャンプ（なければデフォルト） |
| `SET_MATCH` | `0x4D` | (order << 14) \| action_ip | マッチ順序とアクションを統合設定 |
| `LITERAL_TRIE_COMMIT` | `0x4E` | (const_id << 14) \| fail_target | リテラルTrie実行＋確定（統合） |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | jump_target | スキップ＋ジャンプ（統合） |

`EMIT`: 呼び出し元に `(token_id, mark_position, current_position - mark_position)` をyield。

`EMIT_AND_JUMP`: トークン発行とジャンプを1命令に統合。埋め込みトークンIDよりも`KEYWORD_LOOKUP`の保留トークンが優先される。

`KEYWORD_LOOKUP`: マーク位置から現在位置までのテキストをキーワードテーブルで検索。見つかった場合は保留中のトークンIDをキーワードのトークンIDに置換。

`CLEAR_BEST`: 最良マッチ追跡をリセットする（`best_match_len = 0`, `best_match_order = 0xFFFF`）。

`SET_MATCH`: 正規表現候補向けの統合命令。引数は `order`（10bit、最大1024）と `action_ip`（14bit、最大16384）をエンコードする。`last_match_order` と `last_match_ip` を設定し、`best_match_*` を必要に応じて更新し、`pos` を `mark` に戻す。

`COMMIT_BEST`: 最良マッチがあれば `pos = mark + best_match_len` に進めて `best_match_ip` にジャンプする。なければ引数のデフォルトオフセットにジャンプする。

`LITERAL_TRIE_RUN`: リテラルTrieを実行し、最長のリテラル一致を探す。成功時は位置を進め、`last_match_len`、`last_match_order`、`last_match_ip`を設定する。VMは`best_match_*`更新と`pos`の`mark`復帰を行う。失敗時は`last_match_len = 0`とし、`pos`を`mark`へ戻す。

`LITERAL_TRIE_COMMIT`: リテラルのみの高速パス。最良マッチをクリアしてからリテラルTrieを実行し、確定する。
- マッチあり: `pos = mark + best_match_len` に進めて `best_match_ip` にジャンプ
- マッチなし: `fail_target` にジャンプ

`EMIT_SKIP_AND_JUMP`: スキップとジャンプを統合する。`mark = pos` にしてから `jump_target` にジャンプする。

### 3.3 バイトコード最適化と互換性

コンパイラは `DFA_RUN_IF_MATCH` / `MATCH_LITERAL_OR_JUMP` / `EMIT_AND_JUMP` / `SET_MATCH` のような統合オペコードを使用することで命令数を削減しています。最長一致処理では `LITERAL_TRIE_RUN` と `SET_MATCH` が最良マッチの更新と `mark` 位置への復帰を合わせて行います。

#### 特殊操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `HALT` | `0xFF` | - | 実行を停止 |

---

## 4. データ構造

### 4.1 DFAテーブル

DFAテーブルは、バイトクラス圧縮によりメモリ使用量を抑える構造になっています。

```
DFATable {
    state_count:   u16          # 状態数（状態0 = デッド状態）
    class_count:   u16          # 等価クラス数
    byte_class:    [u8; 256]    # バイト → クラスマッピング
    transitions:   [u16; state_count × class_count]  # 状態 × クラス → 次状態
    accept_states: Map<u16, u16>  # 状態 → token_id（予約）
}
```

#### 実行
```
function dfa_run(table, input, pos):
    state = 1  # 開始状態（0はデッド状態）
    last_accept_pos = -1

    while pos < input.length:
        byte = input[pos]
        class = table.byte_class[byte]
        state = table.transitions[state * class_count + class]

        if state == 0:  # デッド状態
            break

        pos += 1

        if state in table.accept_states:
            last_accept_pos = pos

    if last_accept_pos >= 0:
        return (true, last_accept_pos)
    else:
        return (false, original_pos)
```

### 4.2 ジャンプテーブル

ジャンプテーブルは、先頭バイトで分岐するために、各バイト値を命令オフセットへ対応付けます。

```
JumpTable {
    entries:        Map<u8, u24>   # バイト → 命令オフセット
    default_offset: u24            # マッチしないバイトのオフセット
}
```

### 4.3 キーワードテーブル

キーワードテーブルは、マッチした文字列をトークンIDへ変換するための対応表です。

```
KeywordTable {
    base_token_id: u16              # キーワードでない場合のデフォルトトークンID
    keywords:      Map<String, u16>  # キーワード文字列 → token_id
}
```

### 4.4 定数プール

定数プールには、`SCAN_UNTIL`、`MATCH_LITERAL`、`SCAN_UNTIL_ESCAPE` で参照する文字列定数やバイナリデータを格納します。

```
ConstantPool {
    entries: [bytes]   # インデックス → 文字列またはバイナリ
}
```

### 4.5 エスケープ設定

`EscapeConfig` は `SCAN_UNTIL_ESCAPE` 用の設定構造体です。定数プールにはバイナリBlobとして格納します。

```
EscapeConfig {
    close_len:  u16
    escape_len: u16
    close:      bytes    # close_len bytes
    escape:     bytes    # escape_len bytes
}
```

### 4.6 リテラルTrie

リテラルTrieは `LITERAL_TRIE_RUN` で使用します。定数プールにはバイナリとして格納します。

```
LiteralTrie {
    node_count: u32
    edge_count: u32
    nodes: [Node; node_count]
    edges: [Edge; edge_count]
}

Node {
    edge_start: u32
    edge_count: u16
    order: u16          # 定義順（0xFFFF = なし）
    action: u32         # アクションオフセット（0xFFFFFFFF = なし）
}

Edge {
    byte: u8
    child_index: u32
}
```

各ノードは `[edge_start, edge_count)` の範囲で子エッジを参照します。エッジは、ノードごとにバイト値の昇順で並べます。

### 4.7 ネイティブ拡張への読み込み

ネイティブ拡張は、§5.1 の CompiledProgram バイナリ（`CompiledProgram#to_binary`）をそのまま受け取り、`lexer_kit_core` の `decode_program` で読み込みます。
読み込みでは、フォーマットバージョンが4であること、各セクションの長さが範囲に収まり、セクションとバイナリ全体がちょうど読み切られること、`modes` が `mode_names` と同じ順であること（7.1節）を確かめます。
VM が誤って読むおそれのある本体も、次のとおり拒否します。
- モード0が `default` でない。同じモード名が2度現れる。
- 命令の外から始まるモードがある。`PUSH_MODE` の引数がどのモードも指さない。
- DFA のバイトのクラスが `class_count` 未満でない。遷移先が `state_count` 未満でない。

定数プールは位置のとおりに保ちます（同じ内容の定数をまとめません）。
そのほかの命令の引数（ジャンプ先、表の番号）は、VM が実行時に確かめ、誤りがあればエラーで停止します（6.2節）。

VM は、読み込んだ表を次のインメモリ表現で持ちます。

```
DFATableNative {
    state_count:  u16
    class_count:  u16
    byte_class:   [u8; 256]
    transitions:  [u16; state_count × class_count]
    accept_tokens: [u16; state_count]  # 0xFFFF = non-accepting
}

JumpTableNative {
    lookup:        [u32; 256]  # Dense byte → offset table
    default_offset: u32        # EOFに使用
}
```

---

## 5. バイナリフォーマット

### 5.1 CompiledProgramバイナリ

すべての複数バイト整数はビッグエンディアン。

```
CompiledProgram バイナリフォーマット:
+----------------------------------------------+
| マジック: "LKT1" (4バイト)                   |
+----------------------------------------------+
| フォーマットバージョン: u16 (現在: 5)        |
+----------------------------------------------+
| ユーザーバージョン: u32                      |
+----------------------------------------------+
| トークン名セクション                          |
|   count: u16                                 |
|   各要素: name_len: u16, name: bytes         |
+----------------------------------------------+
| モード名セクション                            |
|   count: u16                                 |
|   各要素: name_len: u16, name: bytes         |
+----------------------------------------------+
| モードセクション                              |
|   count: u16                                 |
|   各要素:                                    |
|     name_len: u16, name: bytes               |
|     offset: u32                              |
+----------------------------------------------+
| 定数プールセクション                          |
|   size: u32                                  |
|   data: bytes                                |
+----------------------------------------------+
| DFAテーブルセクション                         |
|   count: u16                                 |
|   各要素:                                    |
|     size: u32                                |
|     data: bytes                              |
+----------------------------------------------+
| ジャンプテーブルセクション                     |
|   count: u16                                 |
|   各要素:                                    |
|     size: u32                                |
|     data: bytes                              |
+----------------------------------------------+
| キーワードテーブルセクション                   |
|   count: u16                                 |
|   各要素:                                    |
|     size: u32                                |
|     data: bytes                              |
+----------------------------------------------+
| トークンメタデータセクション                   |
|   count: u16                                 |
|   各要素: token_id: u16, json_len: u16        |
|           json: bytes                        |
+----------------------------------------------+
| 命令セクション                                |
|   count: u32                                 |
|   各要素: 命令 (4バイト)                      |
+----------------------------------------------+
```

### 5.2 DFAテーブルバイナリ

```
DFATable バイナリフォーマット:
+----------------------------------------------+
| state_count: u16                             |
| class_count: u16                             |
+----------------------------------------------+
| byte_class: [u8; 256]                        |
+----------------------------------------------+
| transitions: [u16; state_count * class_count]|
+----------------------------------------------+
| accept_count: u16                            |
| 各要素: state: u16, token_id: u16            |
+----------------------------------------------+
```

### 5.3 ジャンプテーブルバイナリ

```
JumpTable バイナリフォーマット:
+----------------------------------------------+
| default_offset: u24                          |
+----------------------------------------------+
| entry_count: u16                             |
| 各要素: byte: u8, offset: u24                |
+----------------------------------------------+
```

### 5.4 キーワードテーブルバイナリ

```
KeywordTable バイナリフォーマット:
+----------------------------------------------+
| base_token_id: u16                           |
+----------------------------------------------+
| keyword_count: u16                           |
| 各要素:                                      |
|   key_len: u16, key: bytes                   |
|   token_id: u16                              |
+----------------------------------------------+
```

### 5.5 定数プールバイナリ

```
ConstantPool バイナリフォーマット:
+----------------------------------------------+
| count: u16                                   |
| 各要素:                                      |
|   len: u32, data: bytes                      |
+----------------------------------------------+
```

フォーマットバージョン3では `len` が u16 でした。
65,535バイトを超える定数（多数のリテラルから作るTrieなど）は、長さの下位16ビットだけが書かれ、読み戻すと壊れていました。
フォーマットバージョン3は、もう読み込みません。

---

## 6. 実行モデル

### 6.1 VM状態

```
VMState {
    pc:           u32      # プログラムカウンタ（実装では ip と呼ぶ）
    pos:          u32      # 入力内の現在バイト位置
    mark:         u32      # マーク位置（トークン開始）
    failed:       bool     # 最後のマッチ操作の結果（失敗ならtrue）
    last_match_len: u32    # 直近のマッチ長（成功時のみ）
    last_match_order: u16  # 直近の定義順
    last_match_ip: u32     # 直近のアクションオフセット
    best_match_len: u32    # 最良マッチの長さ
    best_match_order: u16  # 最良マッチの定義順
    best_match_ip: u32     # 最良マッチのアクションオフセット
    pending_token_id: u16  # 発行するトークンID（KEYWORD_LOOKUPで変更可能）
    has_pending_token: bool # pending_token_idの有効フラグ
    mode:         u16      # 現在のモードID
    mode_sp:      u8       # モードスタックポインタ
    mode_stack:   [u16]    # モードIDのスタック
    last_emit_pos: u32     # 最後のemit/skip時の位置
    zero_progress_count: u16 # 連続ゼロ長emit/skip回数
    input:        bytes    # 入力バッファ
}
```

### 6.2 実行ループ

以下の疑似コードは説明用であり、実行可能ではありません。Rust実装が唯一の正とします。

ゼロ進捗検出: `EMIT` / `EMIT_SKIP` / `EMIT_AND_JUMP` / `EMIT_SKIP_AND_JUMP` は、`pos` が進まない操作が `MAX_ZERO_PROGRESS_TOKENS`（100）回連続した場合に、エラーとして停止します。

命令数の上限: 入力を消費しないまま `MAX_STEPS_PER_TOKEN`（10,000）命令を実行すると、エラーとして停止します。この数は、トークンを発行したとき、または入力を読み飛ばしたときに数え直します。

正常な終了は `HALT`（または最後の命令を越えること）だけです。それ以外の停止はすべて実行時エラーで、それまでに集めたトークンは捨てます。命令数とゼロ進捗の上限、モードスタックのオーバーフロー、未知のオペコード、プログラムの外を指すジャンプ先がこれに当たります。Ruby からは `LexerKit::VMError` が発生します。

```
function execute(program, input):
    state = VMState {
        pc: program.modes[:default],
        pos: 0,
        mark: 0,
        failed: true,
        last_match_len: 0,
        last_match_order: 0xFFFF,
        last_match_ip: 0,
        best_match_len: 0,
        best_match_order: 0xFFFF,
        best_match_ip: 0,
        pending_token_id: 0,
        has_pending_token: false,
        mode: 0,
        mode_sp: 0,
        mode_stack: [],
        last_emit_pos: 0,
        zero_progress_count: 0,
        input: input
    }

    while true:
        instr = program.instructions[state.pc]
        state.pc += 1

        switch instr.opcode:
            case HALT:
                return

            case MARK:
                state.mark = state.pos

            case DFA_RUN:
                (success, new_pos) = dfa_run(
                    program.dfa_tables[instr.arg],
                    state.input,
                    state.pos
                )
                if success:
                    matched = new_pos - state.pos
                    state.pos = new_pos
                    state.failed = false
                    state.last_match_len = matched
                else:
                    state.failed = true
                    state.last_match_len = 0

            case DFA_RUN_IF_MATCH:
                dfa_id = (instr.arg >> 14) & 0x3FF
                fail_target = instr.arg & 0x3FFF
                (success, new_pos) = dfa_run(
                    program.dfa_tables[dfa_id],
                    state.input,
                    state.pos
                )
                if success:
                    matched = new_pos - state.pos
                    state.pos = new_pos
                    state.failed = false
                    state.last_match_len = matched
                    # pcは既にインクリメント済み、次の命令へ
                else:
                    state.failed = true
                    state.last_match_len = 0
                    state.pc = fail_target  # 失敗時は直接ジャンプ

            case MATCH_LITERAL:
                literal = program.constant_pool[instr.arg]
                if input_matches(state, literal):
                    state.failed = false
                    state.pos += literal.length
                    state.last_match_len = literal.length
                else:
                    state.failed = true
                    state.last_match_len = 0

            case MATCH_LITERAL_OR_JUMP:
                const_id = (instr.arg >> 14) & 0x3FF
                fail_target = instr.arg & 0x3FFF
                literal = program.constant_pool[const_id]
                if input_matches(state, literal):
                    state.failed = false
                    state.pos += literal.length
                    state.last_match_len = literal.length
                else:
                    state.failed = true
                    state.last_match_len = 0
                    state.pc = fail_target

            case MATCH_RANGE:
                min = (instr.arg >> 8) & 0xFF
                max = instr.arg & 0xFF
                if state.pos < input.length:
                    byte = input[state.pos]
                    if min <= byte <= max:
                        state.failed = false
                        state.pos += 1
                        state.last_match_len = 1
                    else:
                        state.failed = true
                        state.last_match_len = 0
                else:
                    state.failed = true
                    state.last_match_len = 0

            case SCAN_UNTIL:
                delimiter = program.constant_pool[instr.arg]
                state.pos = find_delimiter(state.input, state.pos, delimiter)

            case SCAN_UNTIL_ESCAPE:
                config = program.constant_pool[instr.arg]
                state.pos = find_delimiter_with_escape(state.input, state.pos, config)

            case LITERAL_TRIE_RUN:
                (success, new_pos, order, action) = trie_run(
                    program.constant_pool[instr.arg],
                    state.input,
                    state.pos
                )
                if success:
                    matched = new_pos - state.pos
                    state.pos = new_pos
                    state.failed = false
                    state.last_match_len = matched
                    state.last_match_order = order
                    state.last_match_ip = action
                    if matched > state.best_match_len or (
                        matched == state.best_match_len and order < state.best_match_order
                    ):
                        state.best_match_len = matched
                        state.best_match_order = order
                        state.best_match_ip = action
                else:
                    state.failed = true
                    state.last_match_len = 0
                state.pos = state.mark

            case SWITCH_BYTE:
                table = program.jump_tables[instr.arg]
                if state.pos < input.length:
                    byte = input[state.pos]
                    state.pc = table.entries.get(byte, table.default_offset)
                else:
                    state.pc = table.default_offset

            case JUMP:
                state.pc = instr.arg

            case JUMP_IF_EOF:
                if state.pos >= input.length:
                    state.pc = instr.arg

            case PUSH_MODE:
                state.mode_stack.push(state.mode)
                state.mode = instr.arg
                state.pc = program.modes[instr.arg]

            case POP_MODE:
                if state.mode_stack is not empty:
                    state.mode = state.mode_stack.pop()
                state.pc = program.modes[state.mode]

            case KEYWORD_LOOKUP:
                table = program.keyword_tables[instr.arg]
                text = input[state.mark:state.pos]
                if text in table.keywords:
                    state.pending_token = table.keywords[text]
                else:
                    state.pending_token = table.base_token_id
                state.has_pending_token = true

            case SET_MATCH:
                state.last_match_order = (instr.arg >> 14) & 0x3FF
                state.last_match_ip = instr.arg & 0x3FFF
                if state.last_match_len > 0 and (
                    state.last_match_len > state.best_match_len or
                    (state.last_match_len == state.best_match_len and state.last_match_order < state.best_match_order)
                ):
                    state.best_match_len = state.last_match_len
                    state.best_match_order = state.last_match_order
                    state.best_match_ip = state.last_match_ip
                state.pos = state.mark

            case CLEAR_BEST:
                state.best_match_len = 0
                state.best_match_order = 0xFFFF
                state.best_match_ip = 0

            case COMMIT_BEST:
                if state.best_match_len > 0:
                    state.pos = state.mark + state.best_match_len
                    state.pc = state.best_match_ip
                else:
                    state.pc = instr.arg

            case EMIT:
                token_id = state.has_pending_token ? state.pending_token : instr.arg
                state.has_pending_token = false
                yield(token_id, state.mark, state.pos - state.mark)
                state.mark = state.pos
            case EMIT_AND_JUMP:
                token_id = (instr.arg >> 14) & 0x3FF
                jump_target = instr.arg & 0x3FFF
                token_id = state.has_pending_token ? state.pending_token : token_id
                state.has_pending_token = false
                yield(token_id, state.mark, state.pos - state.mark)
                state.mark = state.pos
                state.pc = jump_target

            case EMIT_SKIP:
                # yieldせずに進める
                state.mark = state.pos

            case EMIT_ERROR:
                yield(instr.arg, state.mark, state.pos - state.mark)
                state.mark = state.pos
```

要点:
- 位置はすべてバイトオフセット。
- `failed` は直近のマッチ結果を表し、失敗時は `last_match_len = 0`。
- `COMMIT_BEST` は `pos = mark + best_match_len` に進めて `best_match_ip` にジャンプする。
- `EMIT`/`EMIT_SKIP` は `mark = pos` を更新する。
- Rustランタイムは発行トークンをフィルタする:
  - 長さ0のトークンはサイレントスキップされる（エラーではない）。
  - 予約ID（0, 2-7）のトークンはサイレントスキップされる。
  - `INVALID_TOKEN_ID`（1）とユーザートークン（8以上）のみが発行される。
  - これは不正なシリアライズデータに対する保護措置である。

### 6.3 モード遷移

モードはコンテキスト依存のレキシングを可能にします。各モードは独自の命令シーケンスを持ちます。

- `PUSH_MODE`: 現在のモードIDをモードスタックに保存し、指定モードの開始オフセットにジャンプ
- `POP_MODE`: モードスタックに要素があればモードIDを復元し、そのモードの開始オフセットにジャンプ
  （スタックが空の場合はモードを変更せず継続）
  （モードスタックの深さは64。戻らないまま65回目の `PUSH_MODE` は実行時エラー）

例: 文字列解析
```
モード: default
  DQUOTE → :string モードをpush

モード: string
  CONTENT → /[^"\\]+/
  ESCAPE  → /\\./
  DQUOTE  → pop (defaultに戻る)
```

---

## 7. シリアライズフォーマット

シリアライズの基本は CompiledProgram の生バイナリです。`.lkb1` バイナリコンテナと `.lkt1` JSONコンテナは配布やCLI向けのラッパーです。

### 7.1 CompiledProgramバイナリ

数値はすべてビッグエンディアン。コンパイル済みバイナリの構造は以下。

```
magic[4]            = "LKT1"
format_version      u16  (現在: 5)
user_version        u32

token_names:
  count             u16
  entries           [u16 length + bytes] * count

mode_names:
  count             u16
  entries           [u16 length + bytes] * count

modes:
  count             u16
  entries           [u16 name_len + name_bytes + u32 offset] * count

constant_pool:
  byte_len          u32
  bytes             constant_pool.to_binary

dfa_tables:
  count             u16
  entries           [u32 byte_len + bytes] * count

jump_tables:
  count             u16
  entries           [u32 byte_len + bytes] * count

keyword_tables:
  count             u16
  entries           [u32 byte_len + bytes] * count

token_meta:
  count             u16
  entries           [u16 token_id + u16 json_len + json_bytes] * count

instructions:
  count             u32
  entries           [4 bytes per instruction] * count
```

`token_meta` はトークンIDごとのJSONオブジェクトを格納する。

`modes` は、`mode_names` と同じ名前を同じ順に並べなければならない。
`PUSH_MODE` の引数はモードID（`mode_names` での位置）で、VM はモードの開始位置を `modes` での位置で引くからである。
2つの並びが食い違う本体は、Ruby の `IR::Serializer` と Rust の `decode_program` のどちらでも読み込みの誤りになる。

書き出すのはフォーマットバージョン5だけである。
Ruby の読み込みも Rust の `decode_program` も、バージョン5だけを読む。
バージョン5で、`SCAN_UNTIL_MATCH` と `SCAN_UNTIL_UNCLOSED` を足し、scan_until と keyword のコンパイルの結果を変えた。
バージョン4のプログラムは、読み込めても古い意味で動くので、読み込まない。
各フィールドに収まらない値は、書き出しの時点で `ArgumentError` になる。

### 7.2 LKB1バイナリコンテナフォーマット

`.lkb1` は先頭に固定ヘッダと任意のTLVメタデータを持つコンテナです。
数値はすべてビッグエンディアン。

```
magic[4]            = "LKB1"
header_version      u16  (現在: 4)
flags               u16
header_len          u32
payload_len         u32
format_version      u16  (CompiledProgramの形式, 現在: 5。読み込みも5だけ)
reserved            u16  (0)
sha256              bytes[32]  (payload hash)
meta_tlv            [type: u16, len: u16, value: bytes] * n
payload             bytes[payload_len]
```

flags (u16):
- bit0: payload 圧縮
- bit1: payload 暗号化
- bit2: sha256 あり
- bit3: meta_tlv あり

TLV types:
- 0x0001: build_id (UTF-8 string)
- 0x0002: source_version (UTF-8 string)
- 0x0003: token_count (u32)
- 0x0004: mode_count (u16)
- 0x0005: instruction_count (u32)
- 0x0006: created_at (u64, UNIX epoch)
- 0x0007: generator_version (UTF-8 string)

SHA-256はpayloadのみを対象とする。

### 7.3 LKT1コンテナフォーマット

lkt1フォーマットはコンパイル済みバイナリを圧縮付きJSONコンテナでラップします。

```json
{
  "format": "lkt1",
  "codec": "deflate+base64",
  "kind": "program",
  "table_version": 2,
  "uncompressed_len": 12345,
  "sha256": "abcd1234...",
  "data": "...Base64エンコードデータ..."
}
```

| フィールド | 型 | 説明 |
|-----------|-----|------|
| `format` | string | 常に "lkt1" (必須) |
| `codec` | string | 圧縮コーデック: "deflate+base64" (必須) |
| `kind` | string | プログラム種別: "program" (必須) |
| `table_version` | integer | フォーマットバージョン (現在: 2) |
| `uncompressed_len` | integer | 圧縮前のバイナリサイズ |
| `sha256` | string | 非圧縮バイナリのSHA-256ハッシュ (必須) |
| `data` | string | Base64エンコード、deflate圧縮されたバイナリ (必須) |

### 7.4 整合性検証

1. JSONコンテナをパース
2. Base64デコード → 圧縮バイト
3. 展開（解凍） → バイナリ
4. 長さが`uncompressed_len`と一致することを確認
5. SHA-256ハッシュが`sha256`と一致することを確認
6. バイナリフォーマットをパース

`.lkb1` は `magic` / `header_version` / `format_version` と payload の `sha256` を検証してから payload をパースする。
生バイナリは `magic` と `format_version` を検証してから直接パースする。

### 7.5 CLI での使い方

```bash
# DSL を .lkt1（JSON コンテナ）にコンパイルする
lexer_kit compile json_lexer.rb
# => json_lexer.lkt1

# DSL を .lkb1（バイナリコンテナ）にコンパイルする
lexer_kit compile json_lexer.rb -o json_lexer.lkb1

# 出力先を指定してコンパイルする
lexer_kit compile json_lexer.rb -o output.lkt1
```

### 7.6 読み込み

```ruby
# カレントディレクトリから読み込む
program = LexerKit.load_lexer("json_lexer.lkt1")
program = LexerKit.load_lexer("json_lexer.lkb1")

# 基準を明示したパスで読み込む
program = LexerKit.load_lexer(File.expand_path("lexers/json_lexer.lkt1", __dir__))
program = LexerKit.load_lexer(File.expand_path("lexers/json_lexer.lkb1", __dir__))

# 低レベルのバイナリ API
binary = compiled_program.to_binary
program = LexerKit::IR::CompiledProgram.from_binary(binary)
```

### 7.7 パスの解決

`LexerKit.load_lexer` は引数 `path` を1つだけ受け取る。
相対パスは、カレントディレクトリ（`Dir.pwd`）から解決する。
ライブラリのコードでは、`File.expand_path(..., __dir__)` で絶対パスを作る。

```ruby
# lib/my_gem/parser.rb の中で

# lib/my_gem/json.lkt1 を読み込む
LexerKit.load_lexer(File.expand_path("json.lkt1", __dir__))

# lib/my_gem/lexers/json.lkb1 を読み込む
LexerKit.load_lexer(File.expand_path("lexers/json.lkb1", __dir__))

# data/lexers/json.lkt1 を読み込む（lib/my_gem/ から見たパス）
LexerKit.load_lexer(File.expand_path("../../data/lexers/json.lkt1", __dir__))
```

## 8. 検証している範囲

字句解析の意味（どの入力からどのトークンの列が出るか）は、[字句解析の意味](semantics.ja.md)が定める。
この文書は、その意味を実現するプログラムの形と VM の動作を定める。
実装が意味の定義に従っていることは、次の道具で確かめる。
道具ごとに、検証している性質と、前提（検証の外にあるもの）を書く。

### 8.1 fmspec の仕様と照合

`formal/fmspec/lexing.rb` は、意味の定義の第1部を fmspec で書いた仕様である。

- **仕様の検査**（`rake formal:fmspec`）：`formal/fmspec/definitions.rb` の8つの定義について、長さ4以下のすべての入力で、決定性、全域性（トークンは1バイト以上で、位置の順に並び、重ならない）、skip の規則の名前のトークンを出さないこと、stack の底が `default` であること、閉じていない scan_until が入力の終わりでだけ起きることを検査する。定義ごとに書いた例とも照らす。
- **実装との照合**（`rake formal:conformance`）：各定義から DSL の定義を作ってコンパイルし、`stream` の結果（トークンの列、終わりのモードの列、閉じていない scan_until）を仕様と比べる。仕様の到達可能な状態と入力の組を、すべて覆う。
- **前提**：定義は5種類以下のバイトを使う小さなもので、入力は長さ4以下である。パターンは、バイト、範囲、連接、選択、繰り返しの木で書き、DSL には対応する Regexp か String として書き出す。そのため、正規表現の構文の解釈（意味の定義の6.3節）は、この照合の外にある。
- CI の `fmspec` のジョブが、固定した fmspec のコミットで、どちらも実行する。

### 8.2 TLA+ のモデル

`formal/tla/` の各モデルは、VM の部品を写し、TLC で小さな上限のすべての状態を調べる。
モデルと検証する不変条件の一覧は `formal/README.md` にある。

- **検証している性質**：モードスタックの範囲（`ModeStack`、`ModeEmit`）、最長一致と定義順（`LongestMatch`、`CommitBest`、`DfaRun`、`TrieRun`）、トークンの範囲が重ならないこと（`TokenSpans`）、ゼロ進捗の停止（`Progress`）、キーワード表の解決（`KeywordLookup`）、区切りの探索が意味の定義の4.4節の scan と一致すること（`ScanUntil`）、ジャンプ表の範囲（`SwitchByte`）、それらを組み合わせた字句解析器（`EndToEnd`）。
- **前提**：モデルは実装のコードを読まない抽象で、実装との対応は手で保つ（`formal/README.md` の「保守方針」）。`EndToEnd` の字句解析器は、どの規則も1バイト以上に一致し、scan_until と delimited を含まない。keyword をモードごとに分けるのはコンパイラで、モデルの外にある。
- CI の `formal` のジョブが、すべてのモデルを検査する。

### 8.3 Kani の証明

`crates/lexer_kit_core/` の `#[cfg(kani)]` のハーネスは、実コードの関数を、記号的な入力の上で検査する（`cargo kani`）。

- **検証している性質**：`scan_until` と `scan_until_escape` が参照（4.4節の scan を写した `scan_ref`）と一致すること、`SWITCH_BYTE`、`COMMIT_BEST`、`PUSH_MODE`、`POP_MODE`、`KEYWORD_LOOKUP`、`EMIT` の各命令の性質、分割引数の復号、`DfaTable::run` と `trie::run` のメモリ安全性。
- **前提**：入力の長さと close、escape の組は、ハーネスごとに小さく固定している。CI では実行しない。

### 8.4 検証の外にあるもの

次のものは、形式的な検証の外にあり、RSpec と Rust の単体テストで確かめる。

- 正規表現の構文解析と DFA の構築（`spec/dfa_spec.rb`、`spec/re2_compatibility_spec.rb`、`spec/property_based_spec.rb`）。
- 本体のシリアライズと読み込み（`spec/serialization_spec.rb`、`spec/program_binary_limits_spec.rb`、`format.rs` の単体テスト）。
- Ruby の層とネイティブ拡張の境界（`spec/native_boundary_spec.rb` など）。境界の規則のうち型で表せないものは `rake nupur:lint` が、VM の中核の未定義動作は Miri（CI の `miri` のジョブ）が検査する。

---

## 付録A: オペコード一覧

| オペコード | 値 | カテゴリ | 説明 |
|-----------|-----|---------|------|
| `DFA_RUN` | `0x01` | DFA | DFAテーブルを実行 |
| `DFA_RUN_IF_MATCH` | `0x02` | DFA | 失敗時ジャンプ先埋め込み型DFA実行 |
| `SCAN_UNTIL` | `0x10` | リテラル | デリミタまでスキャン |
| `MATCH_LITERAL` | `0x12` | リテラル | 固定文字列をマッチ |
| `SCAN_UNTIL_ESCAPE` | `0x13` | リテラル | エスケープ付きデリミタをスキャン |
| `MATCH_RANGE` | `0x14` | リテラル | バイト範囲をマッチ |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | リテラル | 失敗時ジャンプ先埋め込みリテラルマッチ |
| `SCAN_UNTIL_MATCH` | `0x17` | リテラル | scan_until の候補 |
| `SCAN_UNTIL_UNCLOSED` | `0x18` | リテラル | 閉じていない scan_until の記録 |
| `LITERAL_TRIE_RUN` | `0x46` | トークン | リテラルTrieを実行 |
| `SWITCH_BYTE` | `0x20` | 制御 | バイト値で分岐 |
| `JUMP` | `0x21` | 制御 | 無条件ジャンプ |
| `JUMP_IF_EOF` | `0x24` | 制御 | EOF時ジャンプ |
| `PUSH_MODE` | `0x30` | モード | モードをスタックにプッシュ |
| `POP_MODE` | `0x31` | モード | モードをスタックからポップ |
| `EMIT` | `0x40` | トークン | トークンを発行 |
| `EMIT_SKIP` | `0x41` | トークン | スキップ（発行なし） |
| `EMIT_ERROR` | `0x42` | トークン | エラートークンを発行 |
| `MARK` | `0x43` | トークン | 位置をマーク |
| `EMIT_AND_JUMP` | `0x44` | トークン | トークン発行＋ジャンプ |
| `KEYWORD_LOOKUP` | `0x45` | トークン | キーワード検索 |
| `CLEAR_BEST` | `0x49` | トークン | 最良マッチ追跡をリセット |
| `COMMIT_BEST` | `0x4C` | トークン | 最良マッチを確定 |
| `SET_MATCH` | `0x4D` | トークン | マッチ順序とアクションを統合設定 |
| `LITERAL_TRIE_COMMIT` | `0x4E` | トークン | リテラルTrie実行＋確定（統合） |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | トークン | スキップ＋ジャンプ（統合） |
| `HALT` | `0xFF` | 特殊 | 実行停止 |

---

## 付録B: 実装ノート

### B.1 パフォーマンス考慮事項

1. 先頭バイトディスパッチ: SWITCH_BYTEでO(1)のトークンタイプ判定
2. バイトクラス圧縮: DFAテーブルサイズを60-80%削減
3. 最長一致: DFAは正しい貪欲マッチングのために最後の受理状態を追跡
4. アロケーションなし: トークンテキストは必要時のみバイトスライスで抽出

### B.2 エラーハンドリング

- マッチしない入力: MATCH_RANGEで(0, 255)を使用して任意のバイトをマッチしエラー回復
- エラートークン: EMIT_ERRORは現在のマッチを発行する。コンパイラは事前にMATCH_RANGEを出すため通常は1バイト（保留トークンがあればそちらが優先される）
- 継続: エラー後、次のバイトから実行を継続

### B.3 制限

| 制限 | 推奨値 |
|------|--------|
| モードスタック深度 | 64 |
| トークン名長、モード名長 | 65535バイト |
| 定数文字列長 | 4294967295バイト |
| DFA状態数 | 65535 |
| 命令数 | 16777215 (24ビット)。ただしジャンプ先が下位14ビットに入る命令があるため、実際には約16,000命令（3.1.1節） |
| keyword を除くトークン数 | 1016（3.1.1節） |

---

## 改訂履歴

| バージョン | 日付 | 変更内容 |
|-----------|------|---------|
| 1.0 | 2026-01 | 初版 |
| 1.1 | 2026-01 | `DFA_RUN_IF_MATCH`オペコード（失敗時ジャンプ先埋め込み）を追加 |
| 1.2 | 2026-01 | バイトコード最適化と統合オペコードを反映 |
| 1.3 | 2026-01 | トークンID予約（1.2節）とトークンフィルタリング仕様を追加 |
| 1.4 | 2026-12 | フォーマットバージョン4（定数長を u32 に）、`modes` と `mode_names` の順序の条件、分割引数の上限を追加 |
| 1.5 | 2026-12 | 実行時エラーによる停止（6.2節）、読み込み時の検査（4.7節）を追加。ジャンプテーブルの幅を u24 に訂正 |
| 1.6 | 2026-12 | フォーマットバージョン5（`SCAN_UNTIL_MATCH`、`SCAN_UNTIL_UNCLOSED`、モードごとの keyword）。バージョン3と4は読み込まない |
| 1.7 | 2026-12 | 字句解析の意味を `semantics.ja.md` に移し、検証している範囲（8節）を追加 |
