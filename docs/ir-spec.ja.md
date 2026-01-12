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

---

## 2. アーキテクチャ

```
┌─────────────────────────────────────────────────────────────┐
│                     CompiledProgram                          │
├─────────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────┐  │
│  │   命令列    │  │ DFAテーブル │  │     定数プール      │  │
│  │ (bytecode)  │  │(byte class) │  │  (文字列リテラル)   │  │
│  └─────────────┘  └─────────────┘  └─────────────────────┘  │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────┐  │
│  │ジャンプテーブル│ │キーワード   │  │   トークン名        │  │
│  │(byte dispatch)│ │  テーブル   │  │   モード名          │  │
│  └─────────────┘  └─────────────┘  └─────────────────────┘  │
└─────────────────────────────────────────────────────────────┘
```

---

## 3. 命令セット

各命令は4バイト: 1バイトのオペコード + 3バイトの引数（ビッグエンディアン、符号なし）。

### 3.1 命令エンコーディング

```
┌────────┬────────┬────────┬────────┐
│ opcode │  arg   │  arg   │  arg   │
│ (u8)   │ (u8)   │ (u8)   │ (u8)   │
└────────┴────────┴────────┴────────┘
         └──────────────────────────┘
              24ビット引数（ビッグエンディアン）
```

### 3.2 オペコードリファレンス

#### DFA操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `DFA_RUN` | `0x01` | table_id | DFAテーブルを現在位置から実行。マッチ結果を設定。 |

セマンティクス: 現在位置からDFAを実行。成功時は位置をマッチ終端に進め`failed = false`と`last_match_len`を設定。失敗時は位置を変更せず`failed = true`と`last_match_len = 0`を設定。

#### リテラル/デリミタ操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `SCAN_UNTIL` | `0x10` | const_id | デリミタが見つかるまでスキャン |
| `SCAN_INDENTED_DELIM` | `0x11` | config_id | インデント付き終端デリミタをスキャン |
| `MATCH_LITERAL` | `0x12` | const_id | 現在位置で固定文字列をマッチ |
| `MATCH_RANGE` | `0x14` | (min << 8) \| max | 範囲内の1バイトをマッチ |
| `LITERAL_TRIE_RUN` | `0x46` | const_id | リテラルTrieを実行 |

`SCAN_UNTIL`: デリミタ文字列（定数プールから取得）が見つかるまで入力をスキャン。デリミタ直前まで位置を進める。デリミタが見つからない場合はEOFまで進む。

`SCAN_INDENTED_DELIM`: 行頭・インデント条件を満たす終端デリミタを探す。Jsonnetの`|||...|||`のような複数行テキストブロックに使用する。引数は定数プール内の設定構造体を指す（4.5節）。

`MATCH_LITERAL`: 現在位置でリテラル文字列のマッチを試行。結果に応じて`failed`と`last_match_len`を設定。

`MATCH_RANGE`: 指定範囲内の1バイトをマッチ。結果に応じて`failed`と`last_match_len`を設定。`arg = (min_byte << 8) | max_byte`。任意のバイトをマッチする場合: `arg = 0x00FF`。

`LITERAL_TRIE_RUN`: リテラルTrieを実行し、最長のリテラル一致を探す。成功時は位置を進め、`last_match_len`、`last_match_order`、`last_match_ip`を設定する。失敗時は位置を変更せず`last_match_len = 0`。

#### 制御フロー操作

| オペコード | 値 | 引数 | 説明 |
|-----------|-----|------|------|
| `SWITCH_BYTE` | `0x20` | table_id | 次のバイトに基づいて分岐 |
| `JUMP` | `0x21` | offset | 無条件ジャンプ |
| `JUMP_IF_FAIL` | `0x23` | offset | 最後のマッチが失敗した場合ジャンプ |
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
| `EMIT_ERROR` | `0x42` | token_id | エラートークンを発行 |
| `MARK` | `0x43` | - | 現在位置をトークン開始としてマーク |
| `KEYWORD_LOOKUP` | `0x45` | table_id | マッチしたテキストをキーワードテーブルで検索 |
| `SET_MATCH_ORDER` | `0x47` | order | 最後のマッチ順序を設定 |
| `SET_MATCH_IP` | `0x48` | offset | 最後のアクションオフセットを設定 |
| `CLEAR_BEST` | `0x49` | - | 最良マッチの追跡をリセット |
| `UPDATE_BEST` | `0x4A` | - | 最良マッチを更新 |
| `RESET_POS` | `0x4B` | - | 位置をマークに戻す |
| `COMMIT_BEST` | `0x4C` | offset | 最良マッチにジャンプ（なければデフォルト） |

`EMIT`: 呼び出し元に `(token_id, mark_position, current_position - mark_position)` をyield。

`KEYWORD_LOOKUP`: マーク位置から現在位置までのテキストをキーワードテーブルで検索。見つかった場合は保留中のトークンIDをキーワードのトークンIDに置換。

`SET_MATCH_ORDER`: `last_match_order` を設定する。

`SET_MATCH_IP`: `last_match_ip` を現在候補のアクションオフセットに設定する。

`CLEAR_BEST`: 最良マッチ追跡をリセットする（`best_match_len = 0`, `best_match_order = 0xFFFF`）。

`UPDATE_BEST`: `last_match_len` が現在の最良長より長い場合、または同じ長さで`last_match_order`が小さい場合に、`best_match_len`、`best_match_order`、`best_match_ip`を更新する。

`RESET_POS`: 位置を `mark` に戻し、次の候補の評価を可能にする。

`COMMIT_BEST`: 最良マッチがあれば `pos = mark + best_match_len` に進めて `best_match_ip` にジャンプする。なければ引数のデフォルトオフセットにジャンプする。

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

### 4.6 リテラルTrie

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

---

## 5. バイナリフォーマット

### 5.1 CompiledProgramバイナリ

すべての複数バイト整数はビッグエンディアン。

```
CompiledProgram バイナリフォーマット:
┌────────────────────────────────────────────┐
│ マジック: "LKT1" (4バイト)                  │
├────────────────────────────────────────────┤
│ フォーマットバージョン: u16                  │
├────────────────────────────────────────────┤
│ ユーザーバージョン: u32                      │
├────────────────────────────────────────────┤
│ トークン名セクション                         │
│   count: u16                                │
│   各要素: name_len: u16, name: bytes        │
├────────────────────────────────────────────┤
│ モード名セクション                           │
│   count: u16                                │
│   各要素: name_len: u16, name: bytes        │
├────────────────────────────────────────────┤
│ モードセクション                             │
│   count: u16                                │
│   各要素:                                   │
│     name_len: u16, name: bytes              │
│     offset: u32                             │
├────────────────────────────────────────────┤
│ 定数プールセクション                         │
│   size: u32                                 │
│   data: bytes                               │
├────────────────────────────────────────────┤
│ DFAテーブルセクション                        │
│   count: u16                                │
│   各要素:                                   │
│     size: u32                               │
│     data: bytes                             │
├────────────────────────────────────────────┤
│ ジャンプテーブルセクション                    │
│   count: u16                                │
│   各要素:                                   │
│     size: u32                               │
│     data: bytes                             │
├────────────────────────────────────────────┤
│ キーワードテーブルセクション                  │
│   count: u16                                │
│   各要素:                                   │
│     size: u32                               │
│     data: bytes                             │
├────────────────────────────────────────────┤
│ 命令セクション                               │
│   count: u32                                │
│   各要素: 命令 (4バイト)                     │
└────────────────────────────────────────────┘
```

### 5.2 DFAテーブルバイナリ

```
DFATable バイナリフォーマット:
┌────────────────────────────────────────────┐
│ state_count: u16                            │
│ class_count: u16                            │
├────────────────────────────────────────────┤
│ byte_class: [u8; 256]                       │
├────────────────────────────────────────────┤
│ transitions: [u16; state_count × class_count]│
├────────────────────────────────────────────┤
│ accept_count: u16                           │
│ 各要素:                                     │
│   state: u16, token_id: u16                 │
└────────────────────────────────────────────┘
```

### 5.3 ジャンプテーブルバイナリ

```
JumpTable バイナリフォーマット:
┌────────────────────────────────────────────┐
│ default_offset: u32                         │
├────────────────────────────────────────────┤
│ entry_count: u16                            │
│ 各要素:                                     │
│   byte: u8, offset: u32                     │
└────────────────────────────────────────────┘
```

### 5.4 キーワードテーブルバイナリ

```
KeywordTable バイナリフォーマット:
┌────────────────────────────────────────────┐
│ base_token_id: u16                          │
├────────────────────────────────────────────┤
│ keyword_count: u16                          │
│ 各要素:                                     │
│   key_len: u16, key: bytes                  │
│   token_id: u16                             │
└────────────────────────────────────────────┘
```

### 5.5 定数プールバイナリ

```
ConstantPool バイナリフォーマット:
┌────────────────────────────────────────────┐
│ count: u16                                  │
│ 各要素:                                     │
│   len: u16, data: bytes                     │
└────────────────────────────────────────────┘
```

---

## 6. 実行モデル

### 6.1 VM状態

```
VMState {
    pc:           u32      # プログラムカウンタ（命令インデックス）
    pos:          u32      # 入力内の現在バイト位置
    mark:         u32      # マーク位置（トークン開始）
    failed:       bool     # 最後のマッチ操作の結果（失敗ならtrue）
    last_match_len: u32    # 直近のマッチ長（成功時のみ）
    last_match_order: u16  # 直近の定義順
    last_match_ip: u32     # 直近のアクションオフセット
    best_match_len: u32    # 最良マッチの長さ
    best_match_order: u16  # 最良マッチの定義順
    best_match_ip: u32     # 最良マッチのアクションオフセット
    pending_token: u16     # 発行するトークンID（KEYWORD_LOOKUPで変更可能）
    has_pending_token: bool # pending_tokenの有効フラグ
    mode:         u16      # 現在のモードID
    mode_stack:   [u16]    # モードIDのスタック
    input:        bytes    # 入力バッファ
}
```

### 6.2 実行ループ

以下の疑似コードは説明用であり、実行可能ではありません。C実装が唯一の正とします。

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
        pending_token: 0,
        has_pending_token: false,
        mode: 0,
        mode_stack: [],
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

            case MATCH_LITERAL:
                literal = program.constant_pool[instr.arg]
                if input_matches(state, literal):
                    state.failed = false
                    state.pos += literal.length
                    state.last_match_len = literal.length
                else:
                    state.failed = true
                    state.last_match_len = 0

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
                else:
                    state.failed = true
                    state.last_match_len = 0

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

### 6.3 モード遷移

モードはコンテキスト依存のレキシングを可能にします。各モードは独自の命令シーケンスを持ちます。

- `PUSH_MODE`: 現在のモードIDをモードスタックに保存し、指定モードの開始オフセットにジャンプ
- `POP_MODE`: モードスタックからモードIDを復元し、そのモードの開始オフセットにジャンプ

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

### 7.1 LKT1コンテナフォーマット

lkt1フォーマットはコンパイル済みプログラムを圧縮付きJSONコンテナでラップします。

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

### 7.2 整合性検証

1. Base64デコード → 圧縮バイト
2. 展開（解凍） → バイナリ
3. 長さが`uncompressed_len`と一致することを確認
4. SHA-256ハッシュが`sha256`と一致することを確認
5. バイナリフォーマットをパース

---

## 付録A: オペコード一覧

| オペコード | 値 | カテゴリ | 説明 |
|-----------|-----|---------|------|
| `DFA_RUN` | `0x01` | DFA | DFAテーブルを実行 |
| `SCAN_UNTIL` | `0x10` | リテラル | デリミタまでスキャン |
| `SCAN_INDENTED_DELIM` | `0x11` | リテラル | インデント付き終端デリミタをスキャン |
| `MATCH_LITERAL` | `0x12` | リテラル | 固定文字列をマッチ |
| `MATCH_RANGE` | `0x14` | リテラル | バイト範囲をマッチ |
| `LITERAL_TRIE_RUN` | `0x46` | リテラル | リテラルTrieを実行 |
| `SWITCH_BYTE` | `0x20` | 制御 | バイト値で分岐 |
| `JUMP` | `0x21` | 制御 | 無条件ジャンプ |
| `JUMP_IF_FAIL` | `0x23` | 制御 | 条件付きジャンプ |
| `JUMP_IF_EOF` | `0x24` | 制御 | EOF時ジャンプ |
| `PUSH_MODE` | `0x30` | モード | モードをスタックにプッシュ |
| `POP_MODE` | `0x31` | モード | モードをスタックからポップ |
| `EMIT` | `0x40` | トークン | トークンを発行 |
| `EMIT_SKIP` | `0x41` | トークン | スキップ（発行なし） |
| `EMIT_ERROR` | `0x42` | トークン | エラートークンを発行 |
| `MARK` | `0x43` | トークン | 位置をマーク |
| `KEYWORD_LOOKUP` | `0x45` | トークン | キーワード検索 |
| `SET_MATCH_ORDER` | `0x47` | トークン | 最後のマッチ順序を設定 |
| `SET_MATCH_IP` | `0x48` | トークン | 最後のアクションを設定 |
| `CLEAR_BEST` | `0x49` | トークン | 最良マッチ追跡をリセット |
| `UPDATE_BEST` | `0x4A` | トークン | 最良マッチを更新 |
| `RESET_POS` | `0x4B` | トークン | 位置をマークに戻す |
| `COMMIT_BEST` | `0x4C` | トークン | 最良マッチを確定 |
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
- エラートークン: EMIT_ERRORで1バイトのエラートークンを発行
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
| 1.0 | 2025-01 | 初版 |
