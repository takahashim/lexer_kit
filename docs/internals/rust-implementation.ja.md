# Rust実装解説

このドキュメントでは、LexerKitのRust拡張実装について説明します。

---

## 0. はじめに

### 0.1 対象読者と範囲

本書は以下の読者を想定しています:

- LexerKitの内部実装を理解したい開発者
- Rust拡張のメンテナンスや改修を行う開発者
- Ruby-Rust連携の実装パターンを学びたい開発者

対象範囲:
- `ext/lexer_kit_rust/` 配下のRustコード
- `lib/lexer_kit/runner.rb` および `lib/lexer_kit/ir/compiled_program.rb` のRust連携部分

### 0.2 本書のゴール

本書を読むことで、以下を理解できるようになります:

1. Rust拡張の全体アーキテクチャとデータフロー
2. Ruby層とRust層の責務分離
3. VMの実行モデルとオペコード体系
4. 安全性保証とエラー処理の設計
5. パフォーマンス最適化の方針

### 0.3 主要用語

| 用語 | 説明 |
|------|------|
| **CompiledProgram** | コンパイル済みの字句解析プログラム。命令列、DFAテーブル、定数プールなどを含む |
| **VM** | バイトコードを解釈実行する仮想マシン |
| **LexStream** | Rust側で実装された低レベルトークンストリーム |
| **Runner** | Ruby側でLexStreamをラップする高レベルAPI |
| **RustHandle** | CompiledProgramのRust側ラッパー（magnus管理） |
| **FastTokenBuffer** | トークンを連続メモリに格納するバッファ |

---

## 1. 全体アーキテクチャ

### 1.1 レイヤ構成

```
┌─────────────────────────────────────────────────────────────┐
│                        Ruby 層                              │
│  ┌─────────────────┐  ┌─────────────────┐                   │
│  │ CompiledProgram │  │     Runner      │                   │
│  │  (Ruby class)   │  │  (Ruby class)   │                   │
│  └────────┬────────┘  └────────┬────────┘                   │
│           │                    │                             │
├───────────┼────────────────────┼─────────────────────────────┤
│           │    Rust 拡張層     │                             │
│  ┌────────▼────────┐  ┌────────▼────────┐                   │
│  │   RustHandle    │  │   LexStream     │                   │
│  │  (magnus管理)   │  │  (rb-sys管理)   │                   │
│  └────────┬────────┘  └────────┬────────┘                   │
│           │                    │                             │
├───────────┼────────────────────┼─────────────────────────────┤
│           │     VM 内部        │                             │
│  ┌────────▼────────────────────▼────────┐                   │
│  │              VmState                  │                   │
│  │   ┌──────┐  ┌──────┐  ┌──────────┐   │                   │
│  │   │ DFA  │  │ Trie │  │ Opcodes  │   │                   │
│  │   └──────┘  └──────┘  └──────────┘   │                   │
│  └──────────────────────────────────────┘                   │
└─────────────────────────────────────────────────────────────┘
```

**責務分担:**

| レイヤ | 責務 |
|--------|------|
| Ruby層 | ユーザーAPI、Token生成、line/col計算、エラー診断 |
| Rust拡張層 | Rubyオブジェクト管理、Ruby-Rust境界処理 |
| VM内部 | バイトコード実行、DFA/Trie実行、トークン収集 |

### 1.2 データフロー

```mermaid
sequenceDiagram
    participant User as ユーザーコード
    participant CP as CompiledProgram
    participant RH as RustHandle
    participant VM as VM
    participant LS as LexStream
    participant R as Runner

    User->>CP: stream(input)
    CP->>RH: create_rust_stream(input)
    RH->>VM: collect_tokens(prog, bytes)
    VM-->>LS: FastTokenBuffer
    LS-->>R: LexStream
    R-->>User: Runner

    loop トークン処理
        User->>R: token_id / text / advance
        R->>LS: 委譲
        LS-->>User: 値
    end
```

### 1.3 主要モジュール一覧と責務

| ファイル | モジュール | 責務 |
|----------|-----------|------|
| `lib.rs` | - | Rubyエントリポイント、RustHandle/RustNative定義 |
| `types.rs` | `types` | データ構造（VmState, DfaTable, Instruction等） |
| `opcodes.rs` | `opcodes` | オペコード定義とハンドラ（32個） |
| `vm.rs` | `vm` | VM実行ループ、トークン収集 |
| `dfa.rs` | `dfa` | DFA実行、scan_until、リテラルマッチ |
| `trie.rs` | `trie` | リテラルトライ探索 |
| `fast_stream.rs` | `fast_stream` | LexStreamクラス（rb-sys直接利用） |
| `deserializer.rs` | `deserializer` | RubyデータからRust構造体への変換 |
| `safety_test.rs` | `safety_test` | Miri検証用テスト |

---

## 2. Ruby ⇄ Rust インターフェース

### 2.1 RustHandle と RustNative モジュール

**RustHandle** は `CompiledProgram` のRust側ラッパーです:

```rust
#[magnus::wrap(class = "LexerKit::IR::RustHandle", free_immediately, size)]
struct RustHandle {
    prog: RefCell<CompiledProgram>,
}
```

- `magnus::wrap` でRubyのTypedDataとして管理
- `free_immediately`: GC時に即座に解放
- `size`: メモリサイズをRubyに報告

**RustNative** は `CompiledProgram` にincludeされるモジュールです:

```rust
// lib.rs での初期化
let rust_native = ir.define_module("RustNative")?;
rust_native.define_method("load_rust_native", ...)?;
rust_native.define_method("rust_native_loaded?", ...)?;
rust_native.define_method("lex_rust_native", ...)?;
rust_native.define_method("create_rust_stream", ...)?;

// CompiledProgramにinclude
rb_sys::rb_include_module(cp, rust_native);
```

### 2.2 Runner と LexStream の役割分離

| クラス | 実装場所 | 役割 |
|--------|---------|------|
| **LexStream** | Rust (fast_stream.rs) | 低レベルトークンバッファ、peek操作 |
| **Runner** | Ruby (runner.rb) | 高レベルAPI、Token生成、line/col計算 |

```ruby
# Runner は LexStream に委譲
class Runner
  def eof?     = @stream.eof?
  def token_id = @stream.token_id
  def start    = @stream.start
  def len      = @stream.len
  def advance  = @stream.advance

  # 高レベル機能は Runner が提供
  def text
    input.byteslice(start, len)
  end

  def make_token
    Core::Token.new(...)
  end
end
```

**設計理由:**
- Rust側は高速なバッファ操作に集中
- Ruby側はTokenオブジェクト生成など高レベル処理を担当
- GCとの連携はRuby側で自然に処理

### 2.3 公開API

#### lowlevel_each（コールバック方式）

```ruby
program.lowlevel_each(input) do |token_id, start, len|
  # 最高速、Tokenオブジェクト生成なし
end
```

内部実装:
```rust
fn lex_native_block(&self, rb_bytes: RString) -> Result<Value, Error> {
    let tokens = vm::collect_tokens(&prog, bytes)?;
    for (token_id, start, length) in tokens {
        ruby.yield_values((token_id, start, length))?;
    }
    Ok(ruby.qnil())
}
```

#### stream（ストリーミング方式）

```ruby
runner = program.stream(input, filename: "test.txt")
until runner.eof?
  puts "#{runner.token_name}: #{runner.text}"
  runner.advance
end
```

内部実装:
```rust
fn create_rust_stream(rb_self: Value, rb_bytes: RString) -> Result<Value, Error> {
    fast_stream::set_current_program(&*prog);
    // LexStream.create(program, input) を呼び出し
    rb_funcall(klass, "create", program, input)
}
```

### 2.4 Rubyから見たライフサイクルと注意点

```
1. CompiledProgram生成
   └─ load_native!() で RustHandle をインスタンス変数に格納

2. stream() 呼び出し
   ├─ create_rust_stream() で LexStream 生成
   │   └─ thread_local で CompiledProgram 参照を渡す
   └─ Runner でラップして返却

3. トークン処理
   └─ Runner → LexStream → FastTokenBuffer

4. GC
   ├─ Runner が解放 → @stream (LexStream) 参照消失
   ├─ LexStream が解放 → FastTokenBuffer (Vec) 解放
   └─ CompiledProgram が解放 → RustHandle 解放
```

**注意点:**

1. **スレッドローカル**: `set_current_program()` はスレッドローカルを使用。マルチスレッドでの同時呼び出しは各スレッドで独立。

2. **VALUE型**: VSCodeでは `u64` と表示されるが、これは `VALUE` の型エイリアス展開。64-bit環境では同じサイズ。

3. **インスタンス変数**: RustHandleは `__lkt_rust__`（非@名）で格納され、Rubyからは直接アクセス不可。

---

## 3. データモデル

### 3.1 CompiledProgram 構造

```rust
pub struct CompiledProgram {
    pub instructions: Vec<Instruction>,      // 命令列
    pub dfa_tables: Vec<DfaTable>,           // DFAテーブル
    pub jump_tables: Vec<JumpTable>,         // ジャンプテーブル
    pub keyword_tables: Vec<KeywordTable>,   // キーワードテーブル
    pub constant_pool: ConstantPool,         // 定数プール
    pub modes: Vec<Mode>,                    // モード情報
    pub default_mode_offset: u32,            // デフォルトモードの開始位置
}
```

Ruby側との対応:
| Rust | Ruby |
|------|------|
| `instructions` | `@instructions` (Array&lt;Instruction&gt;) |
| `dfa_tables` | `@dfa_tables` (Array&lt;DFATable&gt;) |
| `constant_pool` | `@constant_pool` (ConstantPool) |
| `modes` | `@mode_offsets` (Hash) |

### 3.2 Instruction とバイトコード

```rust
pub struct Instruction {
    pub opcode: u8,      // オペコード
    pub arg_hi: u8,      // 引数上位8ビット
    pub arg_mid: u8,     // 引数中位8ビット
    pub arg_lo: u8,      // 引数下位8ビット
}

impl Instruction {
    pub fn arg(&self) -> u32 {
        ((self.arg_hi as u32) << 16)
            | ((self.arg_mid as u32) << 8)
            | (self.arg_lo as u32)
    }
}
```

**バイトコード形式:** 4バイト固定長
```
[opcode:8][arg_hi:8][arg_mid:8][arg_lo:8]
```

**引数エンコーディング:**
- 単一引数: 24ビット全体を使用
- 複合引数: 上位10ビット + 下位14ビット（PackedArg）

```rust
pub struct PackedArg {
    pub upper: u16,  // 上位10ビット (bits 23:14)
    pub lower: u32,  // 下位14ビット (bits 13:0)
}
```

### 3.3 DFA / JumpTable / KeywordTable

#### DfaTable

```rust
pub struct DfaTable {
    pub state_count: u16,        // 状態数
    pub class_count: u16,        // クラス数
    pub byte_class: Vec<u8>,     // バイト→クラス変換（256エントリ）
    pub transitions: Vec<u16>,   // 遷移テーブル (state × class)
    pub accept_tokens: Vec<u16>, // 受理状態→トークンID
}
```

**定数:**
```rust
pub const DFA_DEAD_STATE: u16 = 0;       // 死状態
pub const DFA_NO_ACCEPT: u16 = 0xFFFF;   // 非受理
```

#### JumpTable

```rust
pub struct JumpTable {
    pub lookup: [u32; 256],     // バイト→オフセット（O(1)）
    pub default_offset: u32,    // EOF時のオフセット
}
```

#### KeywordTable

```rust
pub struct KeywordTable {
    pub base_token_id: u16,          // 非マッチ時のトークンID
    pub entries: Vec<KeywordEntry>,  // キーワード一覧
}

pub struct KeywordEntry {
    pub keyword: Vec<u8>,    // キーワード文字列
    pub token_id: u16,       // マッチ時のトークンID
}
```

### 3.4 ConstantPool / Mode / TokenMeta

#### ConstantPool

```rust
pub struct ConstantPool {
    pub entries: Vec<ConstantEntry>,
}

pub struct ConstantEntry {
    pub data: Vec<u8>,  // バイナリデータ
}
```

用途:
- リテラル文字列
- Trieバイナリデータ
- デリミタ文字列

#### Mode

```rust
pub struct Mode {
    pub start_offset: u32,  // モードの開始命令オフセット
}
```

#### TokenMeta（Ruby側のみ）

```ruby
# Ruby側で管理
@token_meta = {
  8 => { channel: :hidden },  # 例: 空白トークン
  9 => { precedence: 10 }     # 例: 演算子トークン
}
```

---

## 4. 実行モデル

### 4.1 VMState と実行ループ

```rust
pub struct VmState<'a> {
    // プログラムと入力
    pub prog: &'a CompiledProgram,
    pub bytes: &'a [u8],

    // 位置管理
    pub pos: usize,              // 現在位置
    pub mark: usize,             // トークン開始位置

    // マッチ状態
    pub last_match_len: usize,   // 直前マッチ長
    pub last_match_order: u16,   // 直前マッチの定義順序
    pub last_match_ip: u32,      // 直前マッチ時のジャンプ先
    pub best_match_len: usize,   // 最良マッチ長
    pub best_match_order: u16,   // 最良マッチの定義順序
    pub best_match_ip: u32,      // 最良マッチ時のジャンプ先

    // 実行制御
    pub ip: u32,                 // 命令ポインタ
    pub mode: u16,               // 現在のモード
    pub mode_stack: [u16; 64],   // モードスタック
    pub mode_sp: u8,             // スタックポインタ
    pub failed: bool,            // 直前操作の成否

    // キーワードルックアップ
    pub pending_token_id: u16,
    pub has_pending_token: bool,

    // 安全性
    pub last_emit_pos: usize,    // 直前emit時の位置
    pub zero_progress_count: u16, // ゼロ進捗カウント
    pub error: Option<&'static str>,
}
```

**実行ループ:**

```rust
pub fn step(vm: &mut VmState) -> StepResult {
    let mut step_count = 0u32;

    while (vm.ip as usize) < vm.prog.instructions.len() {
        let instr = &vm.prog.instructions[vm.ip as usize];
        step_count += 1;

        // 無限ループ検出
        if step_count > MAX_STEPS_PER_TOKEN {
            return StepResult::Halt;
        }

        // HALT命令
        if instr.opcode == OP_HALT {
            return StepResult::Halt;
        }

        // オペコード実行
        let (result, emit) = opcodes::execute(vm, instr.opcode, instr.arg());

        match result {
            VmResult::Emit => {
                if let Some(emit_result) = emit {
                    return StepResult::Emit(emit_result);
                }
            }
            VmResult::Halt => return StepResult::Halt,
            VmResult::Continue => {}
        }
    }

    StepResult::Halt
}
```

### 4.2 emit / skip / jump の流れ

```
┌─────────────────────────────────────────────────────────────┐
│                      トークン処理フロー                      │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│   MARK                                                      │
│     │  mark = pos                                           │
│     ▼                                                       │
│   DFA_RUN / MATCH_LITERAL / ...                            │
│     │  マッチング実行                                        │
│     ▼                                                       │
│   ┌─────────────┐                                           │
│   │ 成功？      │                                           │
│   └──────┬──────┘                                           │
│     Yes  │  No                                              │
│     ▼    └──────────────────────┐                           │
│   EMIT token_id                 │                           │
│     │  yield(token_id,          │                           │
│     │        mark,              ▼                           │
│     │        pos - mark)   JUMP_IF_FAIL                     │
│     │  mark = pos               │                           │
│     ▼                           ▼                           │
│   JUMP loop_start          エラー処理                        │
│                                                             │
└─────────────────────────────────────────────────────────────┘
```

**EMIT操作:**
```rust
fn op_emit(vm: &mut VmState, arg: u32) -> (VmResult, Option<EmitResult>) {
    let token_id = if vm.has_pending_token {
        vm.has_pending_token = false;
        vm.pending_token_id
    } else {
        arg as u16
    };

    let emit = EmitResult {
        token_id,
        start: vm.mark,
        length: vm.pos - vm.mark,
    };

    vm.mark = vm.pos;  // markを更新
    vm.ip += 1;

    // ゼロ進捗検出
    if check_zero_progress(vm) == VmResult::Halt {
        return (VmResult::Halt, None);
    }

    (VmResult::Emit, Some(emit))
}
```

### 4.3 pending_token の扱いと keyword lookup

```rust
fn op_keyword_lookup(vm: &mut VmState, arg: u32) {
    let table_id = arg as usize;
    let table = &vm.prog.keyword_tables[table_id];

    // マッチしたテキストを取得
    let text = &vm.bytes[vm.mark..vm.pos];

    // キーワード検索
    for entry in &table.entries {
        if entry.keyword == text {
            vm.pending_token_id = entry.token_id;
            vm.has_pending_token = true;
            vm.ip += 1;
            return;
        }
    }

    // 非マッチ時はベーストークンID
    vm.pending_token_id = table.base_token_id;
    vm.has_pending_token = true;
    vm.ip += 1;
}
```

**使用例:**
```
# "if" がキーワード、それ以外は IDENT
DFA_RUN identifier_dfa
KEYWORD_LOOKUP keyword_table  # pending_token_id をセット
EMIT 0                        # pending_token_id を使用
```

### 4.4 ゼロ進捗検出

```rust
pub const MAX_ZERO_PROGRESS_TOKENS: u16 = 100;

fn check_zero_progress(vm: &mut VmState) -> VmResult {
    if vm.pos == vm.last_emit_pos {
        // 位置が進んでいない
        vm.zero_progress_count += 1;
        if vm.zero_progress_count >= MAX_ZERO_PROGRESS_TOKENS {
            return VmResult::Halt;  // 無限ループとして停止
        }
    } else {
        // 位置が進んだ
        vm.zero_progress_count = 0;
        vm.last_emit_pos = vm.pos;
    }
    VmResult::Continue
}
```

---

## 5. オペコード体系

### 5.1 オペコード一覧（32個）

| カテゴリ | オペコード | 値 | 説明 |
|----------|-----------|-----|------|
| **DFA** | `OP_DFA_RUN` | 0x01 | DFA実行 |
| | `OP_DFA_RUN_IF_MATCH` | 0x02 | DFA実行（失敗時ジャンプ内蔵） |
| **デリミタ** | `OP_SCAN_UNTIL` | 0x10 | デリミタまでスキャン |
| | `OP_MATCH_LITERAL` | 0x12 | リテラルマッチ |
| | `OP_SCAN_UNTIL_ESCAPE` | 0x13 | エスケープ付きスキャン |
| | `OP_MATCH_RANGE` | 0x14 | バイト範囲マッチ |
| | `OP_MATCH_LITERAL_OR_JUMP` | 0x16 | リテラルマッチ（失敗時ジャンプ） |
| **分岐** | `OP_SWITCH_BYTE` | 0x20 | バイトでジャンプテーブル参照 |
| | `OP_JUMP` | 0x21 | 無条件ジャンプ |
| | `OP_JUMP_IF_FAIL` | 0x23 | 失敗時ジャンプ |
| | `OP_JUMP_IF_EOF` | 0x24 | EOF時ジャンプ |
| **モード** | `OP_PUSH_MODE` | 0x30 | モードプッシュ |
| | `OP_POP_MODE` | 0x31 | モードポップ |
| **トークン** | `OP_EMIT` | 0x40 | トークン出力 |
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
| **制御** | `OP_HALT` | 0xFF | 実行停止 |

### 5.2 統合オペコードと最適化

頻出パターンを1命令で実行する統合オペコード:

| 統合オペコード | 等価な命令列 |
|---------------|-------------|
| `DFA_RUN_IF_MATCH` | `DFA_RUN` + `JUMP_IF_FAIL` |
| `EMIT_AND_JUMP` | `EMIT` + `JUMP` |
| `EMIT_SKIP_AND_JUMP` | `EMIT_SKIP` + `JUMP` |
| `MATCH_LITERAL_OR_JUMP` | `MATCH_LITERAL` + `JUMP_IF_FAIL` |
| `SET_MATCH` | `SET_MATCH_ORDER` + `SET_MATCH_IP` |
| `LITERAL_TRIE_COMMIT` | `CLEAR_BEST` + `LITERAL_TRIE_RUN` + `COMMIT_BEST` |

**PackedArg形式:**
```rust
// DFA_RUN_IF_MATCH: dfa_id (10bit) + fail_target (14bit)
let packed = PackedArg::from_u32(arg);
let dfa_id = packed.upper as usize;
let fail_target = packed.lower;
```

### 5.3 旧互換オペコードの扱い

以下のオペコードは旧バージョンとの互換性のために残されています:

- `OP_SET_MATCH_ORDER` / `OP_SET_MATCH_IP`: 現在は `OP_SET_MATCH` に統合
- `OP_CLEAR_BEST` / `OP_UPDATE_BEST` / `OP_RESET_POS`: `LITERAL_TRIE_COMMIT` で代替可能

新規コンパイルでは統合オペコードが優先されますが、旧バージョンのバイナリファイルをロードするために個別オペコードも引き続きサポートされます。

---

## 6. DFA / Trie 実装詳細

### 6.1 DFA 実行とゼロ長マッチ

```rust
impl DfaTable {
    pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
        let mut state: u16 = 1;  // 開始状態（0は死状態）
        let mut last_accept: Option<DfaMatch> = None;

        // 開始状態が受理状態かチェック（ゼロ長マッチ対応）
        if self.accept_tokens[state as usize] != DFA_NO_ACCEPT {
            last_accept = Some(DfaMatch { length: 0 });
        }

        for (i, &byte) in bytes.iter().enumerate() {
            let cls = self.byte_class[byte as usize];
            let idx = (state as usize) * (self.class_count as usize)
                    + (cls as usize);

            state = self.transitions[idx];

            if state == DFA_DEAD_STATE {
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

**ゼロ長マッチの発生条件:**
- `a*` のようなパターンで開始状態が受理状態
- 最終的にはトークン収集時にフィルタされる（9.1節参照）

### 6.2 Literal Trie のフォーマット

```
┌─────────────────────────────────────────────────────────────┐
│                    Trie バイナリフォーマット                  │
├─────────────────────────────────────────────────────────────┤
│ Header (8 bytes)                                            │
│   node_count: u32 (big-endian)                              │
│   edge_count: u32 (big-endian)                              │
├─────────────────────────────────────────────────────────────┤
│ Nodes (12 bytes × node_count)                               │
│   edge_start: u32  - edges配列内の開始位置                   │
│   edge_len:   u16  - このノードからの辺の数                  │
│   order:      u16  - 定義順序（0xFFFF = 非受理）             │
│   action:     u32  - アクションIP（0xFFFFFFFF = 非受理）     │
├─────────────────────────────────────────────────────────────┤
│ Edges (5 bytes × edge_count)                                │
│   byte:      u8   - 遷移バイト                               │
│   child_idx: u32  - 子ノードインデックス                     │
└─────────────────────────────────────────────────────────────┘
```

### 6.3 Trie 実行と最長一致

```rust
pub fn run(trie: &[u8], input: &[u8]) -> Option<TrieMatch> {
    let node_count = read_u32(&trie[0..4]);
    let edge_count = read_u32(&trie[4..8]);

    let mut best: Option<TrieMatch> = None;
    let mut node_idx: u32 = 0;
    let mut pos = 0;

    while pos < input.len() {
        let node_ptr = 8 + (node_idx as usize) * 12;
        let edge_start = read_u32(&trie[node_ptr..]);
        let edge_len = read_u16(&trie[node_ptr + 4..]);

        // 遷移先を探す
        let byte = input[pos];
        let mut child_idx: Option<u32> = None;

        for i in 0..edge_len {
            let edge_ptr = 8 + node_count * 12 + (edge_start + i) * 5;
            if trie[edge_ptr] == byte {
                child_idx = Some(read_u32(&trie[edge_ptr + 1..]));
                break;
            }
        }

        match child_idx {
            Some(idx) => {
                node_idx = idx;
                pos += 1;

                // アクションがあれば最良候補を更新
                let action = read_u32(&trie[node_ptr + 8..]);
                if action != 0xFFFFFFFF {
                    let order = read_u16(&trie[node_ptr + 6..]);
                    if best.is_none() || pos > best.unwrap().length {
                        best = Some(TrieMatch { length: pos, order, action_ip: action });
                    }
                }
            }
            None => break,
        }
    }

    best
}
```

---

## 7. ストリーミング実装

### 7.1 LexStream の設計方針

**設計原則:**
1. **Rubyオブジェクト生成ゼロ**: トークン情報はプリミティブで返却
2. **境界越え最小化**: バッチ収集後にRuby側でイテレート
3. **RefCellオーバーヘッド回避**: rb-sys直接使用

**rb-sys直接使用の理由:**
```rust
// magnusのTypedDataはRefCellを使用
#[magnus::wrap(...)]
struct MyStruct {
    data: RefCell<Data>,  // borrow()/borrow_mut() のオーバーヘッド
}

// rb-sysは生のRuby APIを呼び出し
unsafe extern "C" fn lex_stream_eof(slf: VALUE) -> VALUE {
    let stream = RTYPEDDATA_GET_DATA(slf) as *mut LexStream;
    if (*stream).buffer.eof() { Qtrue } else { Qfalse }
}
```

### 7.2 FastTokenBuffer（Vecベース）

```rust
pub struct FastTokenBuffer {
    /// Flat array: [token_id, start, len] × count
    data: Vec<i32>,
    /// Number of tokens (data.len() / 3)
    count: usize,
    /// Current position
    index: usize,
}

const STRIDE: usize = 3;

impl FastTokenBuffer {
    pub fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        let count = tokens.len();
        let mut data = Vec::with_capacity(count * STRIDE);

        for (token_id, start, length) in tokens {
            // i32範囲チェック（2GB制限）
            if start > i32::MAX as usize || length > i32::MAX as usize {
                return Err("token position exceeds maximum value");
            }
            data.push(token_id as i32);
            data.push(start as i32);
            data.push(length as i32);
        }

        Ok(Self { data, count, index: 0 })
    }

    #[inline(always)]
    pub fn token_id(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE]
        }
    }

    #[inline(always)]
    pub fn advance(&mut self) {
        if self.index < self.count {
            self.index += 1;
        }
    }
}
```

メモリ管理はVecに委譲されますが、走査時にはチェックのオーバーヘッドを減らすためunsafeな関数を使用します。

### 7.3 thread_local でのプログラム参照

magnusとrb-sys間でプログラム参照を渡す際、引数経由では型変換が複雑になるため、thread_localを使用します:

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

fn take_current_program() -> *const CompiledProgram {
    CURRENT_PROGRAM.with(|p| {
        let ptr = *p.borrow();
        *p.borrow_mut() = ptr::null();  // 取得後クリア
        ptr
    })
}
```

**使用フロー:**
```rust
// RustNative::create_rust_stream (magnus側)
fast_stream::set_current_program(&*prog);
rb_funcall(LexStream, "create", ...);

// LexStream.create (rb-sys側)
let prog_ptr = take_current_program();
if prog_ptr.is_null() {
    rb_raise("LexStream.create must be called via CompiledProgram#stream");
}
```

### 7.4 Runner が提供する高レベルAPI

```ruby
class Runner
  # LexStreamへの委譲（高速）
  def eof?     = @stream.eof?
  def token_id = @stream.token_id
  def advance  = @stream.advance

  # Runner独自の機能（Ruby実装）
  def text
    input.byteslice(start, len)
  end

  def make_token
    @source ||= Core::Source.new(input, filename: @filename)
    Core::Token.new(
      id: token_id,
      name: @program.token_name(token_id),
      start: start,
      len: len,
      source: @source,
      meta: @program.token_meta[token_id]
    )
  end

  def line_col
    @source ||= Core::Source.new(input, filename: @filename)
    @source.line_col(start)
  end
end
```

**遅延評価の活用:**
- `@source` は初回アクセス時に生成
- エラーがない場合、`make_token` や `line_col` を呼ばなければSourceは生成されない

---

## 8. 例外・エラー処理

### 8.1 VM実行エラー

VM実行中に発生するエラー:

| エラー | 検出場所 | 処理 |
|--------|---------|------|
| モードスタックオーバーフロー | `op_push_mode` | `vm.error` にメッセージ設定、Halt |
| モードスタックアンダーフロー | `op_pop_mode` | デフォルトモードに遷移（エラーではない） |
| 無限ループ | `check_zero_progress` | Halt |
| ステップ数超過 | `step()` | Halt |

```rust
fn op_push_mode(vm: &mut VmState, arg: u32) -> VmResult {
    if vm.mode_sp as usize >= MAX_MODE_STACK {
        vm.error = Some("mode stack overflow: exceeded maximum depth of 64");
        return VmResult::Halt;
    }
    // ...
}
```

### 8.2 ロード時検証とエラー分類

deserializer.rsでのロード時検証:

```rust
fn parse_ruby_data(rb_data: RHash) -> Result<CompiledProgram, Error> {
    // 必須フィールドの検証
    let instructions = rb_data.get("instructions")
        .ok_or_else(|| Error::new(...))?;

    // DFAテーブルの検証
    for dfa in dfa_tables {
        if dfa.transitions.len() != dfa.state_count * dfa.class_count {
            return Err(Error::new(...));
        }
    }

    // ...
}
```

### 8.3 Ruby側への例外伝播

```rust
// Result<T, &'static str> → Ruby例外
let tokens = vm::collect_tokens(&prog, bytes)
    .map_err(|e| Error::new(ruby.exception_runtime_error(), e))?;

// magnus::Error → Ruby例外（自動伝播）
fn lex_native(&self, rb_bytes: RString) -> Result<RArray, Error> {
    // ...?  で自動的にRuby例外に変換
}
```

Ruby側での捕捉:
```ruby
begin
  program.stream(input)
rescue RuntimeError => e
  # VM実行エラー（モードスタックオーバーフローなど）
end
```

---

## 9. 安全性と境界条件

### 9.1 トークンフィルタリング（ゼロ長/予約ID）

VMは内部的にゼロ長や予約IDのトークンを発行する場合があるため、収集時にサイレントスキップします:

```rust
/// トークンID予約
/// - 0:   Internal sentinel (発行されない)
/// - 1:   INVALID (エラートークン)
/// - 2-7: Reserved (将来のために予約)
/// - 8+:  User-defined tokens
const INVALID_TOKEN_ID: u16 = 1;
const FIRST_USER_TOKEN_ID: u16 = 8;

fn is_valid_token_id(token_id: u16) -> bool {
    token_id == INVALID_TOKEN_ID || token_id >= FIRST_USER_TOKEN_ID
}

pub fn collect_tokens(...) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    // ...
    match step(&mut vm) {
        StepResult::Emit(emit) => {
            // フィルタリング（サイレントスキップ）
            if emit.length > 0 && is_valid_token_id(emit.token_id) {
                tokens.push((emit.token_id, emit.start, emit.length));
            }
        }
        // ...
    }
}
```

| 条件 | 処理 | 理由 |
|------|------|------|
| `length == 0` | スキップ | ゼロ長マッチは正当に発生しうるが、パーサーの期待に合わない |
| `token_id` が 0, 2-7 | スキップ | 予約IDを排除し、不正なシリアライズデータを防ぐ |

**注意:** エラーではなくサイレントスキップ。呼び出し側には「なかったこと」になる。

### 9.2 無限ループ防止（MAX_ZERO_PROGRESS）

```rust
pub const MAX_ZERO_PROGRESS_TOKENS: u16 = 100;
pub const MAX_STEPS_PER_TOKEN: u32 = 10_000;
```

2段階の防止策:
1. **ゼロ進捗検出**: emit/skip後に位置が進んでいなければカウントアップ
2. **ステップ数制限**: 1トークンあたりの命令実行数を制限

### 9.3 入力サイズ制限とi32境界

```rust
impl FastTokenBuffer {
    pub fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        for (token_id, start, length) in tokens {
            if start > i32::MAX as usize || length > i32::MAX as usize {
                return Err("token position exceeds maximum value (input too large)");
            }
            // ...
        }
        Ok(...)
    }
}
```

**制限:** 入力サイズは約2GB（i32::MAX）まで。これを超える場合はエラー。

---

## 10. パフォーマンス設計

### 10.1 Ruby境界越え最小化

**問題:** Ruby-Rust間の呼び出しにはオーバーヘッドがある

**対策:**
1. **バッチ収集**: VM実行中はRubyを呼ばない
2. **連続メモリ**: トークンをフラット配列に格納
3. **プリミティブ返却**: Rubyオブジェクトではなくi32/VALUEで返却

```rust
// 悪い例: 毎回Rubyに戻る
while !eof {
    let token = vm.step();  // Rust
    yield_to_ruby(token);   // Ruby呼び出し
}

// 良い例: バッチ収集
let tokens = vm::collect_tokens(&prog, bytes);  // 全トークン収集
for token in tokens {
    // Rust内でループ
}
```

### 10.2 バッチ収集 vs ストリーム

| 方式 | API | 用途 |
|------|-----|------|
| **バッチ** | `lowlevel_each { }` | 全トークンを一度に処理 |
| **ストリーム** | `stream()` → Runner | lookahead、途中停止 |

内部的にはどちらも `vm::collect_tokens()` を呼び、全トークンをメモリに格納します。ストリーム方式はその後インデックスで走査します。

### 10.3 典型的なボトルネックと対策

| ボトルネック | 対策 |
|-------------|------|
| DFA遷移テーブル参照 | バイトクラスで圧縮（256→少数） |
| 分岐予測ミス | SWITCH_BYTEでO(1)ジャンプ |
| キャッシュミス | 連続メモリレイアウト |
| GCプレッシャー | Tokenオブジェクト遅延生成 |

---

## 11. テスト・検証

### 11.1 safety_test.rs と Miri

```bash
# Miriでテストを実行
cargo +nightly miri test
```

Miriは以下を検出:
- メモリリーク
- Use-after-free
- 二重解放
- データ競合
- 境界外アクセス

### 11.2 テストカテゴリと狙い

| カテゴリ | テスト数 | 検証内容 |
|----------|----------|----------|
| FastTokenBuffer | 10 | 配列アクセス、境界チェック、メモリ解放 |
| DFA | 4 | 空DFA、空入力、マッチ/非マッチ |
| scan_until/match_literal | 6 | エスケープ処理、デリミタ検索 |
| Trie | 5 | 不正データ、空入力、最長一致 |
| VM | 6 | 空プログラム、モードスタック、キーワード |
| ストレステスト | 2 | 大量トークン、大量配列アクセス |

### 11.3 回帰テストの観点

1. **バイナリ互換性**: 旧バージョンの.lkb1ファイルが正しくロードできるか
2. **エッジケース**: 空入力、巨大入力、不正なバイトコード
3. **並行実行**: thread_localの正しさ

---

## 12. 既知の制約と今後の課題

### 12.1 API上の制約（Runner/LexStream）

1. **LexStream直接アクセス不可**: 公開APIは `stream()` → Runner のみ
2. **入力サイズ制限**: 約2GB（i32::MAX）
3. **バックトラック不可**: `pos` は前方のみ移動

### 12.2 互換性・仕様拡張余地

**トークンID予約:**
- 0: 内部センチネルとして予約（外部には発行しない）
- 2-7: 将来の特殊トークン用に予約

**オペコード空き:**
- 0x03-0x0F: DFAカテゴリ
- 0x17-0x1F: デリミタカテゴリ
- 0x22, 0x25-0x2F: 分岐カテゴリ
- 0x32-0x3F: モードカテゴリ
- 0x50-0xFE: 未使用

### 12.3 TODO / 将来改善案

1. **ストリーミング真のlazy化**: 現在は全トークン収集後に走査。大規模ファイルでは途中停止の恩恵が薄い
2. **並列トークン化**: 複数スレッドでの分割処理
3. **JITコンパイル**: 頻出パターンのネイティブコード化
4. **SIMD活用**: scan_untilでのAVX2/NEON最適化

---

## 付録A: 旧互換命令

現行コンパイラは `OP_SCAN_INDENTED_DELIM` / `OP_ADVANCE_MATCH` を新規生成しません。  
これらは過去のコンパイル済みバイナリを実行する互換性のため、実装側にのみ残しています。

---

## 付録B: ファイル一覧

| ファイル | 行数目安 | 責務 |
|----------|---------|------|
| `lib.rs` | 250 | Rubyエントリポイント |
| `types.rs` | 320 | データ構造定義 |
| `opcodes.rs` | 750 | オペコードハンドラ |
| `vm.rs` | 270 | VM実行ループ |
| `dfa.rs` | 220 | DFA/scan_until実装 |
| `trie.rs` | 210 | Trie実装 |
| `fast_stream.rs` | 480 | LexStreamクラス |
| `deserializer.rs` | 300 | Rubyデータ変換 |
| `safety_test.rs` | 500 | Miriテスト |
