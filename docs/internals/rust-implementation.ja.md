# Rust実装仕様

このドキュメントでは、LexerKitのRust拡張実装について説明します。

## 概要

Rust実装は、C実装との並行実装としてベンチマーク比較用に開発されました。magnus + rb-sysによるRuby拡張として実装され、全28オペコードをサポートしています。

```mermaid
flowchart TB
    subgraph "Ruby層"
        A[CompiledProgram]
        B[LexStream]
    end

    subgraph "Rust拡張"
        C[RustHandle]
        D[RustNative module]
        E[FastLexStream]
    end

    subgraph "Rust内部"
        F[VM]
        G[DFA実行]
        H[Trie探索]
        I[FastTokenBuffer]
    end

    A -->|load_rust_native| D
    D -->|内部参照| C
    C -->|lex_native| F
    C -->|create_fast_stream| E
    E -->|参照| I
    F --> G
    F --> H
    F -->|バッチ収集| I
```

#### 関連ファイル
- `ext/lexer_kit_rust/src/lib.rs` - Rubyエントリポイント、RustHandle/RustNative定義
- `ext/lexer_kit_rust/src/types.rs` - データ構造（VmState, DfaTable, Instruction等）
- `ext/lexer_kit_rust/src/opcodes.rs` - オペコードハンドラ（28個）
- `ext/lexer_kit_rust/src/vm.rs` - VM実行ループ、トークン収集
- `ext/lexer_kit_rust/src/dfa.rs` - DFA実行、scan_until、リテラルマッチ
- `ext/lexer_kit_rust/src/trie.rs` - リテラルトライ探索
- `ext/lexer_kit_rust/src/fast_stream.rs` - 高速ストリームAPI（rb-sys直接利用）
- `ext/lexer_kit_rust/src/safe_ptr.rs` - 安全なポインタ操作パターン例
- `ext/lexer_kit_rust/src/safety_test.rs` - Miri検証用テスト

## 1. Ruby API

### RustHandle クラス

`LexerKit::IR::RustHandle`はコンパイル済みプログラムのRust側ラッパーです。

```ruby
# 内部で使用される（直接使用は推奨されない）
handle = LexerKit::IR::RustHandle.load_from_ruby(data_hash)
tokens = handle.lex_native(input_bytes)
```

### RustNative モジュール

`LexerKit::IR::RustNative`は`CompiledProgram`にincludeされるモジュールです。

```ruby
# CompiledProgram に自動的にincludeされる
program.load_rust_native(data)
program.rust_native_loaded?  # => true
program.lex_rust_native(input) { |token_id, start, len| ... }
stream = program.create_rust_stream(input)
```

### FastLexStream クラス

`LexerKit::FastLexStream`は高速なトークンストリームAPIを提供します。

```ruby
stream = program.create_rust_stream(input)

until stream.eof?
  token_id = stream.token_id
  start = stream.start
  len = stream.len
  text = stream.text_from(input)

  # 先読み
  next_token_id = stream.peek_token_id(1)

  stream.advance
end
```

## 2. データ構造

### VmState

VM実行状態を保持する構造体です。

```rust
pub struct VmState<'a> {
    pub prog: &'a CompiledProgram,
    pub bytes: &'a [u8],
    pub pos: usize,          // 現在位置
    pub mark: usize,         // マーク位置（トークン開始位置）

    // マッチング状態
    pub last_match_len: usize,
    pub last_match_order: u16,
    pub last_match_ip: u32,
    pub best_match_len: usize,
    pub best_match_order: u16,
    pub best_match_ip: u32,

    // 実行制御
    pub ip: u32,             // 命令ポインタ
    pub mode: u16,
    pub mode_stack: [u16; MAX_MODE_STACK],
    pub mode_sp: u8,
    pub failed: bool,

    // キーワードルックアップ
    pub pending_token_id: u16,
    pub has_pending_token: bool,

    // 無限ループ検出
    pub last_emit_pos: usize,
    pub zero_progress_count: u16,
    pub error: Option<&'static str>,
}
```

### CompiledProgram

コンパイル済みプログラムを保持する構造体です。

```rust
pub struct CompiledProgram {
    pub instructions: Vec<Instruction>,
    pub dfa_tables: Vec<DfaTable>,
    pub jump_tables: Vec<JumpTable>,
    pub keyword_tables: Vec<KeywordTable>,
    pub constant_pool: ConstantPool,
    pub modes: Vec<Mode>,
    pub default_mode_offset: u32,
}
```

### FastTokenBuffer

高速トークンバッファは、Ruby境界越えを最小化するためにトークンを連続メモリに格納します。

```rust
#[repr(C)]
pub struct FastTokenBuffer {
    data: *mut i32,      // [token_id, start, len] × count
    capacity: usize,     // 確保済み要素数
    count: usize,        // トークン数
    index: usize,        // 現在位置
}
```

## 3. C実装との差異

### メモリ管理

| 項目 | C実装 | Rust実装 |
|------|-------|----------|
| 確保 | `malloc`, `calloc` | `Box<T>`, `Vec<T>` |
| 解放 | `free` | `Drop`トレイト |
| 文字列 | `uint8_t*` + 長さ | `&[u8]`スライス |
| 所有権 | 手動管理 | コンパイラによる追跡 |

### オペコードディスパッチ

C実装では関数ポインタテーブルを使用しますが、Rust実装では`match`式を使用します。

```rust
// Rust: match式によるディスパッチ
pub fn execute(vm: &mut VmState, opcode: u8, arg: u32) -> (VmResult, Option<EmitResult>) {
    match opcode {
        OP_HALT => (VmResult::Halt, None),
        OP_DFA_RUN => {
            op_dfa_run(vm, arg);
            (VmResult::Continue, None)
        }
        OP_EMIT | OP_EMIT_ERROR => op_emit(vm, arg),
        // ...
        _ => (VmResult::Halt, None),
    }
}
```

### エラー処理

| 項目 | C実装 | Rust実装 |
|------|-------|----------|
| 戻り値 | 整数コード（0=成功, -1=失敗） | `Result<T, E>` |
| NULL | `NULL`ポインタチェック | `Option<T>` |
| 境界チェック | 手動 | 自動（パニック） or `.get()` |

```rust
// Rust: Result型によるエラー処理
pub fn collect_tokens(
    prog: &CompiledProgram,
    bytes: &[u8],
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    let mut vm = VmState::new(prog, bytes);
    let mut tokens = Vec::new();

    loop {
        match step(&mut vm) {
            StepResult::Emit(emit) => {
                tokens.push((emit.token_id, emit.start, emit.length));
            }
            StepResult::Halt => {
                if let Some(err) = vm.error {
                    return Err(err);
                }
                break;
            }
        }
    }

    Ok(tokens)
}
```

## 4. オペコード一覧

Rust実装でサポートされる全28オペコード:

| カテゴリ | オペコード | 値 | 説明 |
|----------|-----------|-----|------|
| DFA | `OP_DFA_RUN` | 0x01 | DFA実行 |
| | `OP_DFA_RUN_IF_MATCH` | 0x02 | DFA実行（失敗時ジャンプ内蔵） |
| デリミタ | `OP_SCAN_UNTIL` | 0x10 | デリミタまでスキャン |
| | `OP_SCAN_INDENTED_DELIM` | 0x11 | インデントデリミタ |
| | `OP_MATCH_LITERAL` | 0x12 | リテラルマッチ |
| | `OP_SCAN_UNTIL_ESCAPE` | 0x13 | エスケープ付きスキャン |
| | `OP_MATCH_RANGE` | 0x14 | バイト範囲マッチ |
| | `OP_ADVANCE_MATCH` | 0x15 | last_match_len分進める |
| | `OP_MATCH_LITERAL_OR_JUMP` | 0x16 | リテラルマッチ（失敗時ジャンプ） |
| 分岐 | `OP_SWITCH_BYTE` | 0x20 | バイトでジャンプテーブル参照 |
| | `OP_JUMP` | 0x21 | 無条件ジャンプ |
| | `OP_JUMP_IF_FAIL` | 0x23 | 失敗時ジャンプ |
| | `OP_JUMP_IF_EOF` | 0x24 | EOF時ジャンプ |
| モード | `OP_PUSH_MODE` | 0x30 | モードプッシュ |
| | `OP_POP_MODE` | 0x31 | モードポップ |
| トークン | `OP_EMIT` | 0x40 | トークン出力 |
| | `OP_EMIT_SKIP` | 0x41 | スキップ（出力なし） |
| | `OP_EMIT_ERROR` | 0x42 | エラートークン出力 |
| | `OP_MARK` | 0x43 | 位置マーク |
| | `OP_EMIT_AND_JUMP` | 0x44 | 出力+ジャンプ |
| | `OP_KEYWORD_LOOKUP` | 0x45 | キーワード検索 |
| | `OP_LITERAL_TRIE_RUN` | 0x46 | Trie実行 |
| | `OP_SET_MATCH_ORDER` | 0x47 | マッチ順序設定 |
| | `OP_SET_MATCH_IP` | 0x48 | マッチIP設定 |
| | `OP_CLEAR_BEST` | 0x49 | 最良マッチクリア |
| | `OP_UPDATE_BEST` | 0x4A | 最良マッチ更新 |
| | `OP_RESET_POS` | 0x4B | 位置リセット |
| | `OP_COMMIT_BEST` | 0x4C | 最良マッチ確定 |
| | `OP_SET_MATCH` | 0x4D | SET_ORDER + SET_IP |
| | `OP_LITERAL_TRIE_COMMIT` | 0x4E | CLEAR + TRIE + COMMIT |
| | `OP_EMIT_SKIP_AND_JUMP` | 0x4F | スキップ+ジャンプ |
| 制御 | `OP_HALT` | 0xFF | 実行停止 |

## 5. DFA実行

DFA実行はC実装と同じアルゴリズムを使用しますが、Rustの安全性保証を活用しています。

```rust
impl DfaTable {
    pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
        // 安全性チェック
        if self.state_count == 0 || self.class_count == 0 {
            return None;
        }

        let mut state: u16 = 1;  // 開始状態
        let mut last_accept: Option<DfaMatch> = None;

        // 開始状態が受理状態かチェック（ゼロ長マッチ対応）
        if self.accept_tokens[state as usize] != DFA_NO_ACCEPT {
            last_accept = Some(DfaMatch { length: 0 });
        }

        for (i, &byte) in bytes.iter().enumerate() {
            let cls = self.byte_class[byte as usize];
            let idx = (state as usize) * (self.class_count as usize) + (cls as usize);

            if idx >= self.transitions.len() {
                break;
            }

            state = self.transitions[idx];

            if state == DFA_DEAD_STATE || state >= self.state_count {
                break;
            }

            if self.accept_tokens[state as usize] != DFA_NO_ACCEPT {
                last_accept = Some(DfaMatch { length: i + 1 });
            }
        }

        last_accept
    }
}
```

## 6. Trie探索

リテラルトライはバイナリフォーマットで格納され、最長一致を探索します。

```mermaid
flowchart TB
    subgraph "Trieバイナリフォーマット"
        H[Header: node_count, edge_count]
        N[Nodes: edge_start, edge_len, order, action]
        E[Edges: byte, child_idx]
    end
    H --> N --> E
```

### フォーマット詳細

```
[Header] 8バイト
  node_count: u32 (big-endian)
  edge_count: u32 (big-endian)

[Nodes] 12バイト × node_count
  edge_start: u32  - edges配列内の開始位置
  edge_len:   u16  - このノードからの辺の数
  order:      u16  - 定義順序（0xFFFF = 非受理）
  action:     u32  - アクションIP（0xFFFFFFFF = 非受理）

[Edges] 5バイト × edge_count
  byte:      u8   - 遷移バイト
  child_idx: u32  - 子ノードインデックス
```

## 7. 性能最適化

### バッチトークン収集

Ruby境界越えを最小化するため、トークンをRust側でまとめて収集します。

```rust
pub fn collect_tokens(
    prog: &CompiledProgram,
    bytes: &[u8],
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    let mut vm = VmState::new(prog, bytes);
    let mut tokens = Vec::new();

    loop {
        match step(&mut vm) {
            StepResult::Emit(emit) => {
                if emit.length > 0 || emit.token_id != 0 {
                    tokens.push((emit.token_id, emit.start, emit.length));
                }
            }
            StepResult::Halt => {
                // Check for error (e.g., mode stack overflow)
                if let Some(err) = vm.error {
                    return Err(err);
                }
                break;
            }
        }
    }

    Ok(tokens)
}
```

### FastLexStream

FastLexStreamはmagnusのRefCellオーバーヘッドを回避するため、rb-sysを直接使用します。

```mermaid
sequenceDiagram
    participant Ruby
    participant FastLexStream
    participant FastTokenBuffer

    Ruby->>FastLexStream: create(handle, input)
    FastLexStream->>FastTokenBuffer: collect_tokens
    FastTokenBuffer-->>FastLexStream: tokens in flat array

    loop トークン処理
        Ruby->>FastLexStream: token_id / start / len
        FastLexStream->>FastTokenBuffer: 直接ポインタアクセス
        FastTokenBuffer-->>Ruby: i32値
    end
```

### thread_local!によるプログラム参照

magnusとrb-sys間でプログラム参照を渡すため、thread_localを使用します。

```rust
thread_local! {
    static CURRENT_PROGRAM: RefCell<*const CompiledProgram> =
        const { RefCell::new(ptr::null()) };
}

pub fn set_current_program(prog: *const CompiledProgram) {
    CURRENT_PROGRAM.with(|p| {
        *p.borrow_mut() = prog;
    });
}
```

## 8. 安全性保証

### 無限ループ検出

ゼロ進行トークンが連続する場合、無限ループとして検出します。

```rust
pub const MAX_ZERO_PROGRESS_TOKENS: u16 = 100;
pub const MAX_STEPS_PER_TOKEN: u32 = 10_000;

fn check_zero_progress(vm: &mut VmState) -> VmResult {
    if vm.pos == vm.last_emit_pos {
        vm.zero_progress_count += 1;
        if vm.zero_progress_count >= MAX_ZERO_PROGRESS_TOKENS {
            return VmResult::Halt;
        }
    } else {
        vm.zero_progress_count = 0;
        vm.last_emit_pos = vm.pos;
    }
    VmResult::Continue
}
```

### モードスタックオーバーフロー

モードスタックの深さを制限しています。

```rust
pub const MAX_MODE_STACK: usize = 64;

fn op_push_mode(vm: &mut VmState, arg: u32) -> VmResult {
    if vm.mode_sp as usize >= MAX_MODE_STACK {
        vm.error = Some("mode stack overflow: exceeded maximum depth of 64");
        return VmResult::Halt;
    }
    // ...
}
```

### 入力サイズ制限

トークン位置がi32範囲を超える場合（2GB以上の入力）はエラーとします。

```rust
impl FastTokenBuffer {
    pub fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        for (i, (token_id, start, length)) in tokens.into_iter().enumerate() {
            if start > i32::MAX as usize || length > i32::MAX as usize {
                return Err("token position exceeds maximum value (input too large)");
            }
            // ...
        }
        Ok(/* ... */)
    }
}
```

## 9. Miri検証

`safety_test.rs`には38のMiri検証可能テストが含まれています。

```bash
# Miriでテストを実行
cargo +nightly miri test
```

### テストカバレッジ

| カテゴリ | テスト数 | 検証内容 |
|----------|----------|----------|
| FastTokenBuffer | 10 | ポインタアクセス、境界チェック、メモリ解放 |
| SafeI32Array | 5 | 手動メモリ管理、容量制限、Vecからの変換 |
| DFA | 4 | 空DFA、空入力、マッチ/非マッチ |
| scan_until/match_literal | 6 | エスケープ処理、デリミタ検索 |
| Trie | 5 | 不正データ、空入力、最長一致 |
| VM | 6 | 空プログラム、モードスタック、キーワード |
| ストレステスト | 2 | 大量トークン、大量配列アクセス |

### 検証される項目
- メモリリークなし
- 未定義動作なし（Use-after-free、二重解放等）
- データ競合なし
- 境界外アクセスなし
