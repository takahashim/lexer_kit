# LexerKit IR仕様書

Version: 1.0

本ドキュメントは、LexerKit中間表現（IR）の正式仕様を提供します。他言語での互換性のあるlexerエンジンの実装を可能にします。

## 目次

1. [概要](#1-概要)
2. [アーキテクチャ](#2-アーキテクチャ)
3. [命令セット](#3-命令セット)
4. [データ構造](#4-データ構造)
5. [バイナリフォーマット](#5-バイナリフォーマット)
6. [実行モデル](#6-実行モデル)
7. [シリアライズフォーマット](#7-シリアライズフォーマット)

---

## 1. 概要

LexerKitはlexer定義をバイトコードベースのIRにコンパイルし、仮想マシンで実行します。IRの設計目標:

- ゼロアロケーション: トークンは `(token_id, start, length)` のタプルで返却
- 決定的実行: DFAベースのマッチングでバックトラックなし
- 移植性: バイナリフォーマットは任意の互換ランタイムでロード可能

### 1.1 設計原則

1. ホットパスはネイティブで: lex中にRubyオブジェクトを生成しない
2. バイトオフセットで位置指定: 全ての位置は文字オフセットではなくバイトオフセット
3. 関心の分離: コンパイルと実行は完全に別フェーズ

### 1.2 トークンID予約

トークンIDは16ビット符号なし整数で、以下のように予約されている:

| ID範囲 | 名前 | 説明 |
|--------|------|------|
| 0 | RESERVED | 内部センチネル（発行されない） |
| 1 | INVALID | エラートークン（マッチしない入力） |
| 2-7 | RESERVED | 将来のために予約 |
| 8以上 | ユーザートークン | ユーザー定義トークン |

VMは有効なIDのトークンのみを発行する:
- `INVALID_TOKEN_ID`（1）: エラートークン用
- ユーザートークン（8以上）

センチネル/予約ID（0, 2-7）または長さ0のトークンはランタイムでサイレントスキップされる。

---

## 2. アーキテクチャ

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

各命令は4バイト: 1バイトのオペコード + 3バイトの引数（ビッグエンディアン、符号なし）。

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

一部の命令は24ビット引数を2つの符号なしフィールドに分割する。

- 10+14分割: 上位10ビット（0-1023）、下位14ビット（0-16383）。
  使用命令: `DFA_RUN_IF_MATCH`, `MATCH_LITERAL_OR_JUMP`, `SET_MATCH`, `EMIT_AND_JUMP`, `LITERAL_TRIE_COMMIT`.
- 8+8分割: 上位8ビット（min byte）、下位8ビット（max byte）。
  使用命令: `MATCH_RANGE`（`arg = (min << 8) | max`）。

### 3.2 オペコードリファレンス

#### DFA操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `DFA_RUN` | `0x01` | table_id | DFAテーブルを現在位置から実行。マッチ結果を設定。 |
| `DFA_RUN_IF_MATCH` | `0x02` | (dfa_id << 14) \| fail_target | 失敗時ジャンプ先埋め込み型DFA実行。 |

`DFA_RUN`: 現在位置からDFAを実行。成功時は位置をマッチ終端に進め`failed = false`と`last_match_len`を設定。失敗時は位置を変更せず`failed = true`と`last_match_len = 0`を設定。開始状態が受理ならゼロ長マッチを許可する。

`DFA_RUN_IF_MATCH`: 単一候補の正規表現トークン用の最適化命令。引数にDFAテーブルID（10bit、最大1024）と失敗時ジャンプ先オフセット（14bit、最大16384）をエンコード。成功時は位置を進めて次の命令へ（`pc++`）。失敗時は直接`fail_target`へジャンプ。開始状態が受理ならゼロ長マッチを許可する。これにより別途`JUMP_IF_FAIL`命令が不要になる。

#### リテラル/デリミタ操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `SCAN_UNTIL` | `0x10` | const_id | デリミタが見つかるまでスキャン |
| `SCAN_INDENTED_DELIM` | `0x11` | config_id | インデント付き終端デリミタをスキャン |
| `MATCH_LITERAL` | `0x12` | const_id | 現在位置で固定文字列をマッチ |
| `SCAN_UNTIL_ESCAPE` | `0x13` | config_id | エスケープを考慮してデリミタまでスキャン |
| `MATCH_RANGE` | `0x14` | (min << 8) \| max | 範囲内の1バイトをマッチ |
| `ADVANCE_MATCH` | `0x15` | - | last_match_len だけ位置を進める |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | (const_id << 14) \| fail_target | 失敗時ジャンプ先埋め込み型リテラルマッチ |
| `LITERAL_TRIE_RUN` | `0x46` | const_id | リテラルTrieを実行 |

`SCAN_UNTIL`: デリミタ文字列（定数プールから取得）が見つかるまで入力をスキャン。デリミタ直前まで位置を進める。デリミタが見つからない場合はEOFまで進む。

`SCAN_INDENTED_DELIM`: 行頭・インデント条件を満たす終端デリミタを探す。Jsonnetの`|||...|||`のような複数行テキストブロックに使用する。引数は定数プール内の設定構造体を指す（4.5節）。

`MATCH_LITERAL`: 現在位置でリテラル文字列のマッチを試行。結果に応じて`failed`と`last_match_len`を設定。

`SCAN_UNTIL_ESCAPE`: エスケープシーケンスを考慮して終端デリミタまでスキャン。定数プールの設定は4.6節を参照。

`MATCH_RANGE`: 指定範囲内の1バイトをマッチ。結果に応じて`failed`と`last_match_len`を設定。`arg = (min_byte << 8) | max_byte`。任意のバイトをマッチする場合: `arg = 0x00FF`。

`ADVANCE_MATCH`: `last_match_len` だけ `pos` を進める。

`MATCH_LITERAL_OR_JUMP`: 単一候補リテラル用の最適化命令。引数に定数ID（10bit、最大1024）と失敗時ジャンプ先（14bit、最大16384）をエンコード。成功時は位置を進めて次の命令へ、失敗時は`fail_target`へ直接ジャンプ。

`LITERAL_TRIE_RUN`: リテラルTrieを実行し、最長のリテラル一致を探す。成功時は位置を進め、`last_match_len`、`last_match_order`、`last_match_ip`を設定する。最適化VMでは`best_match_*`更新と`pos`の`mark`復帰（旧`UPDATE_BEST`+`RESET_POS`相当）を内蔵する。失敗時は`last_match_len = 0`とし、`pos`を`mark`へ戻す。

#### 制御フロー操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `SWITCH_BYTE` | `0x20` | table_id | 次のバイトに基づいて分岐 |
| `JUMP` | `0x21` | offset | 無条件ジャンプ |
| `JUMP_IF_FAIL` | `0x23` | offset | 最後のマッチが失敗した場合ジャンプ（旧互換） |
| `JUMP_IF_EOF` | `0x24` | offset | 入力終端の場合ジャンプ |

`SWITCH_BYTE`: 位置を進めずに次のバイトを読み取り、ジャンプテーブルを検索して対応するオフセットにジャンプ。バイトがテーブルにない場合はデフォルトオフセットにジャンプ。

#### モード操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `PUSH_MODE` | `0x30` | mode_id | モードをスタックにプッシュ |
| `POP_MODE` | `0x31` | - | スタックからモードをポップ、モード開始位置にジャンプ |

モードスタック: 最大深度は実装依存（推奨: 64）。スタックアンダーフローはエラー。

#### トークン操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `EMIT` | `0x40` | token_id | マーク位置から現在位置までのトークンを発行 |
| `EMIT_SKIP` | `0x41` | - | 発行せずに進める（スキップ） |
| `EMIT_ERROR` | `0x42` | token_id | エラートークンを発行（保留トークンがあればそれを優先） |
| `MARK` | `0x43` | - | 現在位置をトークン開始としてマーク |
| `EMIT_AND_JUMP` | `0x44` | (token_id << 14) \| jump_target | トークン発行＋ジャンプを1命令に統合 |
| `KEYWORD_LOOKUP` | `0x45` | table_id | マッチしたテキストをキーワードテーブルで検索 |
| `SET_MATCH_ORDER` | `0x47` | order | 最後のマッチ順序を設定（旧互換） |
| `SET_MATCH_IP` | `0x48` | offset | 最後のアクションオフセットを設定（旧互換） |
| `CLEAR_BEST` | `0x49` | - | 最良マッチの追跡をリセット |
| `UPDATE_BEST` | `0x4A` | - | 最良マッチを更新（旧互換） |
| `RESET_POS` | `0x4B` | - | 位置をマークに戻す（旧互換） |
| `COMMIT_BEST` | `0x4C` | offset | 最良マッチにジャンプ（なければデフォルト） |
| `SET_MATCH` | `0x4D` | (order << 14) \| action_ip | マッチ順序とアクションを統合設定 |
| `LITERAL_TRIE_COMMIT` | `0x4E` | (const_id << 14) \| fail_target | リテラルTrie実行＋確定（統合） |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | jump_target | スキップ＋ジャンプ（統合） |

`EMIT`: 呼び出し元に `(token_id, mark_position, current_position - mark_position)` をyield。

`EMIT_AND_JUMP`: トークン発行とジャンプを1命令に統合。埋め込みトークンIDよりも`KEYWORD_LOOKUP`の保留トークンが優先される。

`KEYWORD_LOOKUP`: マーク位置から現在位置までのテキストをキーワードテーブルで検索。見つかった場合は保留中のトークンIDをキーワードのトークンIDに置換。

`SET_MATCH_ORDER`: `last_match_order` を設定する。旧`.lkt1`互換のため残している。

`SET_MATCH_IP`: `last_match_ip` を現在候補のアクションオフセットに設定する。旧`.lkt1`互換のため残している。

`CLEAR_BEST`: 最良マッチ追跡をリセットする（`best_match_len = 0`, `best_match_order = 0xFFFF`）。

`SET_MATCH`: 正規表現候補向けの統合命令。引数は `order`（10bit、最大1024）と `action_ip`（14bit、最大16384）をエンコードする。`last_match_order` と `last_match_ip` を設定し、`best_match_*` を必要に応じて更新し、`pos` を `mark` に戻す（`SET_MATCH_ORDER` + `SET_MATCH_IP` + `UPDATE_BEST` + `RESET_POS` 相当）。

`UPDATE_BEST`: `last_match_len` が現在の最良長より長い場合、または同じ長さで`last_match_order`が小さい場合に、`best_match_len`、`best_match_order`、`best_match_ip`を更新する。旧`.lkt1`互換のため残している。

`RESET_POS`: 位置を `mark` に戻し、次の候補の評価を可能にする。旧`.lkt1`互換のため残している。

`COMMIT_BEST`: 最良マッチがあれば `pos = mark + best_match_len` に進めて `best_match_ip` にジャンプする。なければ引数のデフォルトオフセットにジャンプする。

`LITERAL_TRIE_COMMIT`: リテラルのみの高速パス。最良マッチをクリアしてからリテラルTrieを実行し、確定する。
- マッチあり: `pos = mark + best_match_len` に進めて `best_match_ip` にジャンプ
- マッチなし: `fail_target` にジャンプ

`EMIT_SKIP_AND_JUMP`: スキップとジャンプを統合する。`mark = pos` にしてから `jump_target` にジャンプする。

### 3.3 バイトコード最適化と互換性

コンパイラは `DFA_RUN_IF_MATCH` / `MATCH_LITERAL_OR_JUMP` / `EMIT_AND_JUMP` / `SET_MATCH` のような統合オペコードを出力して命令数を削減する。最長一致処理では `LITERAL_TRIE_RUN` と `SET_MATCH` が `UPDATE_BEST` + `RESET_POS` 相当の挙動を内蔵する。旧 `.lkt1` 互換のため `JUMP_IF_FAIL` / `UPDATE_BEST` / `RESET_POS` / `SET_MATCH_ORDER` / `SET_MATCH_IP` はVMに残っている。

#### 特殊操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `HALT` | `0xFF` | - | 実行を停止 |

---

## 4. データ構造

### 4.1 DFAテーブル

DFAテーブルはバイトクラス圧縮を使用してメモリ使用量を削減します。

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

ジャンプテーブルは先頭バイトディスパッチ用にバイトを命令オフセットにマップします。

```
JumpTable {
    entries:        Map<u8, u32>   # バイト → 命令オフセット
    default_offset: u32            # マッチしないバイトのオフセット
}
```

### 4.3 キーワードテーブル

キーワードテーブルはマッチした文字列をトークンIDにマップします。

```
KeywordTable {
    base_token_id: u16              # キーワードでない場合のデフォルトトークンID
    keywords:      Map<String, u16>  # キーワード文字列 → token_id
}
```

### 4.4 定数プール

SCAN_UNTIL、MATCH_LITERAL、SCAN_INDENTED_DELIMで使用する文字列定数またはバイナリ。

```
ConstantPool {
    entries: [bytes]   # インデックス → 文字列またはバイナリ
}
```

### 4.5 テキストブロック設定

SCAN_INDENTED_DELIMで使用する設定構造体。定数プール内にバイナリとして格納する。

```
TextBlockConfig {
    version:     u8       # フォーマットバージョン（2固定）
    flags:       u8       # 設定フラグ
    open_len:    u16      # 開始デリミタ長（ビッグエンディアン）
    close_len:   u16      # 終了デリミタ長（ビッグエンディアン）
    escape_len:  u16      # エスケープ長（ビッグエンディアン）
    close:       bytes    # 終了デリミタ [close_len bytes]
    escape:      bytes    # エスケープ [escape_len bytes, 省略可]
}
```

ヘッダサイズ: 8バイト (version + flags + open_len + close_len + escape_len)

注意: インデント部分のタブは許可されず、lexer失敗となる。コンテンツ内のタブは許可。

#### フラグ

| Bit | Mask | 名前 | 説明 |
|-----|------|------|------|
| 0 | `0x01` | has_escape | エスケープを使用 |
| 1 | `0x02` | indent_same_or_less | インデントが同じか浅い場合に終了 |

#### インデントモード

| モード | フラグ | 説明 |
|--------|--------|------|
| `:same_or_less` | `0x02` セット | 開始デリミタのインデント以下で終了（Jsonnet形式） |
| `:none` | `0x02` クリア | 行頭であれば任意の位置で終了（HEREDOC形式） |

### 4.6 エスケープ設定

SCAN_UNTIL_ESCAPE 用の設定構造体。定数プールにバイナリBlobとして格納する。

```
EscapeConfig {
    close_len:  u16
    escape_len: u16
    close:      bytes    # close_len bytes
    escape:     bytes    # escape_len bytes
}
```

### 4.7 リテラルTrie

LITERAL_TRIE_RUNで使用するリテラルTrie。定数プール内にバイナリとして格納する。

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

各ノードは `[edge_start, edge_count)` の範囲で子エッジを参照する。エッジはノードごとにバイト順で並べる。

### 4.8 ネイティブローダー形式（load_from_ruby）

これらは `load_from_ruby` がRubyデータをネイティブ拡張に読み込む際のインメモリ形式であり、`.lkt1` や `.lkb1` のシリアライズ形式ではない。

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
| フォーマットバージョン: u16 (現在: 3)        |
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
| default_offset: u32                          |
+----------------------------------------------+
| entry_count: u16                             |
| 各要素: byte: u8, offset: u32                |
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
|   len: u16, data: bytes                      |
+----------------------------------------------+
```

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

以下の疑似コードは説明用であり、実行可能ではありません。C実装が唯一の正とします。

ゼロ進捗検出: `EMIT` / `EMIT_SKIP` / `EMIT_AND_JUMP` / `EMIT_SKIP_AND_JUMP` は、`pos` が進まない操作が `MAX_ZERO_PROGRESS_TOKENS` 連続した場合に停止します。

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

            case ADVANCE_MATCH:
                state.pos += state.last_match_len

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

            case SCAN_INDENTED_DELIM:
                config = parse_text_block_config(program.constant_pool[instr.arg])
                state.pos = find_indented_delimiter(
                    state.input,
                    state.pos,
                    config.close,
                    config.escape,
                    config.flags,
                    config.open_len
                )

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

            case JUMP_IF_FAIL:
                if state.failed:
                    state.pc = instr.arg

            case JUMP_IF_EOF:
                if state.pos >= input.length:
                    state.pc = instr.arg

            case PUSH_MODE:
                state.mode_stack.push(state.mode)
                state.mode = instr.arg
                state.pc = program.modes[instr.arg]

            case POP_MODE:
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

            case SET_MATCH_ORDER:
                state.last_match_order = instr.arg

            case SET_MATCH_IP:
                state.last_match_ip = instr.arg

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

            case UPDATE_BEST:
                if state.last_match_len > 0 and (
                    state.last_match_len > state.best_match_len or
                    (state.last_match_len == state.best_match_len and state.last_match_order < state.best_match_order)
                ):
                    state.best_match_len = state.last_match_len
                    state.best_match_order = state.last_match_order
                    state.best_match_ip = state.last_match_ip

            case RESET_POS:
                state.pos = state.mark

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
- `POP_MODE`: モードスタックからモードIDを復元し、そのモードの開始オフセットにジャンプ
  （モードスタック深さは64に制限され、オーバーフロー時は停止）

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
format_version      u16  (現在: 3)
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

`token_meta` はトークンIDごとのJSONオブジェクトを格納する。現行の読み込みはフォーマットバージョン3を前提とする。

### 7.2 LKB1バイナリコンテナフォーマット

`.lkb1` は先頭に固定ヘッダと任意のTLVメタデータを持つコンテナです。
数値はすべてビッグエンディアン。

```
magic[4]            = "LKB1"
header_version      u16  (現在: 4)
flags               u16
header_len          u32
payload_len         u32
format_version      u16  (CompiledProgramの形式, 現在: 3)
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

---

## 付録A: オペコード一覧

| オペコード | 値 | カテゴリ | 説明 |
|-----------|-----|---------|------|
| `DFA_RUN` | `0x01` | DFA | DFAテーブルを実行 |
| `DFA_RUN_IF_MATCH` | `0x02` | DFA | 失敗時ジャンプ先埋め込み型DFA実行 |
| `SCAN_UNTIL` | `0x10` | リテラル | デリミタまでスキャン |
| `SCAN_INDENTED_DELIM` | `0x11` | リテラル | インデント付き終端デリミタをスキャン |
| `MATCH_LITERAL` | `0x12` | リテラル | 固定文字列をマッチ |
| `SCAN_UNTIL_ESCAPE` | `0x13` | リテラル | エスケープ付きデリミタをスキャン |
| `MATCH_RANGE` | `0x14` | リテラル | バイト範囲をマッチ |
| `ADVANCE_MATCH` | `0x15` | リテラル | 最後のマッチ長だけ進める |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | リテラル | 失敗時ジャンプ先埋め込みリテラルマッチ |
| `LITERAL_TRIE_RUN` | `0x46` | リテラル | リテラルTrieを実行 |
| `SWITCH_BYTE` | `0x20` | 制御 | バイト値で分岐 |
| `JUMP` | `0x21` | 制御 | 無条件ジャンプ |
| `JUMP_IF_FAIL` | `0x23` | 制御 | 条件付きジャンプ（旧互換） |
| `JUMP_IF_EOF` | `0x24` | 制御 | EOF時ジャンプ |
| `PUSH_MODE` | `0x30` | モード | モードをスタックにプッシュ |
| `POP_MODE` | `0x31` | モード | モードをスタックからポップ |
| `EMIT` | `0x40` | トークン | トークンを発行 |
| `EMIT_SKIP` | `0x41` | トークン | スキップ（発行なし） |
| `EMIT_ERROR` | `0x42` | トークン | エラートークンを発行 |
| `MARK` | `0x43` | トークン | 位置をマーク |
| `EMIT_AND_JUMP` | `0x44` | トークン | トークン発行＋ジャンプ |
| `KEYWORD_LOOKUP` | `0x45` | トークン | キーワード検索 |
| `SET_MATCH_ORDER` | `0x47` | トークン | 最後のマッチ順序を設定（旧互換） |
| `SET_MATCH_IP` | `0x48` | トークン | 最後のアクションを設定（旧互換） |
| `CLEAR_BEST` | `0x49` | トークン | 最良マッチ追跡をリセット |
| `UPDATE_BEST` | `0x4A` | トークン | 最良マッチを更新（旧互換） |
| `RESET_POS` | `0x4B` | トークン | 位置をマークに戻す（旧互換） |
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
| トークン名長 | 65535バイト |
| 定数文字列長 | 65535バイト |
| DFA状態数 | 65535 |
| 命令数 | 16777215 (24ビット) |

---

## 改訂履歴

| バージョン | 日付 | 変更内容 |
|-----------|------|---------|
| 1.3 | 2026-01 | トークンID予約（1.2節）とトークンフィルタリング仕様を追加 |
| 1.2 | 2026-01 | バイトコード最適化と統合オペコード、旧互換オペコードを反映 |
| 1.1 | 2026-01 | `DFA_RUN_IF_MATCH`オペコード（失敗時ジャンプ先埋め込み）を追加 |
| 1.0 | 2026-01 | 初版 |
