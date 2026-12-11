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
- `crates/lexer_kit_core/`（Rubyに依存しない中核）と `ext/lexer_kit_rust/`（Ruby拡張）配下のRustコード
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
| **RustHandle** | 本体（`IR::Serializer` のバイト列）からRust側で読み込んだCompiledProgramを包むRubyオブジェクト |
| **TokenBuffer** | トークンを連続メモリに格納するバッファ（`lexer_kit_core`） |
| **Nupur** | Ruby拡張のバインディング層。`vendor/nupur` に写して使う |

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
│  │ (Nupur TypedData)│  │(Nupur TypedData)│                   │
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
| Rust拡張層（`ext/lexer_kit_rust`） | Rubyオブジェクト管理、Ruby-Rust境界処理。Rubyとのやりとりはすべて Nupur を通す |
| VM内部（`crates/lexer_kit_core`） | 本体の読み込み、バイトコード実行、DFA/Trie実行、トークン収集。Rubyに依存しない |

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
    VM-->>LS: TokenBuffer
    LS-->>R: LexStream
    R-->>User: Runner

    loop トークン処理
        User->>R: token_id / text / advance
        R->>LS: 委譲
        LS-->>User: 値
    end
```

### 1.3 主要モジュール一覧と責務

`crates/lexer_kit_core/src/`（Rubyに依存しない中核）:

| ファイル | モジュール | 責務 |
|----------|-----------|------|
| `lib.rs` | - | 公開するモジュールと `decode_program`、`TokenBuffer` の再公開 |
| `format.rs` | `format` | 本体（`IR::Serializer` のバイト列）の読み込みと検査 |
| `types.rs` | `types` | データ構造（VmState, DfaTable, Instruction等） |
| `opcodes.rs` | `opcodes` | オペコード定義とハンドラ（25個） |
| `vm.rs` | `vm` | VM実行ループ、トークン収集 |
| `dfa.rs` | `dfa` | DFA実行、scan_until、リテラルマッチ |
| `trie.rs` | `trie` | リテラルトライ探索 |
| `token_buffer.rs` | `token_buffer` | トークンの平坦な配列と先読み |
| `safety_test.rs` | `safety_test` | Miri検証用テスト |

`ext/lexer_kit_rust/src/`（Ruby拡張）:

| ファイル | モジュール | 責務 |
|----------|-----------|------|
| `lib.rs` | - | `Init_lexer_kit_rust`、RustHandle と RustNative の定義、入力の字句解析 |
| `fast_stream.rs` | `fast_stream` | LexStreamクラス |

---

## 2. Ruby ⇄ Rust インターフェース

### 2.1 RustHandle と RustNative モジュール

**RustHandle** は、本体から読み込んだ `CompiledProgram` を包むRubyオブジェクトです。
Nupur の `TypedType` で、Rustの構造体（ペイロード）をRubyのTypedDataとして包みます:

```rust
/// A program decoded from its binary.
pub(crate) struct ProgramBox {
    prog: CompiledProgram,
}

impl Payload for ProgramBox {}

static PROGRAM: TypedType<ProgramBox> = TypedType::base(c"LexerKit::IR::RustHandle");
static PROGRAM_CLASS: RbConst<DataClass> = RbConst::new();
```

- ペイロードはRubyの値を持ちません。GCのマーク、解放、メモリサイズの報告は Nupur のコールバックが行います。
- `TypedType` は、データ型、構造体、スロットの数を一つの値にまとめます。別の構造体として読み出すコードはコンパイルできません。
- クラスは `define_data_class` で作り、アロケータを持ちません（`RustHandle.new` はできません）。

**RustNative** は `CompiledProgram` にincludeされるモジュールです:

```rust
// Included into CompiledProgram, defined in Ruby before the extension is loaded.
let rust_native = ir.define_module("RustNative")?;
rust_native.define_method("load_rust_native", method!(load_rust_native, 1))?;
rust_native.define_method("rust_native_loaded?", method!(rust_native_loaded, 0))?;
rust_native.define_method("lex_rust_native", method!(lex_rust_native, 1))?;
rust_native.define_method("each_rust_native", method!(each_rust_native, 1))?;
rust_native.define_method("create_rust_stream", method!(create_rust_stream, 1))?;
if ir.const_defined(ruby, "CompiledProgram")? {
    if let Some(program) = nupur::rb::RClass::from_value(ir.const_get(ruby, "CompiledProgram")?) {
        program.include_module(rust_native)?;
    }
}
```

`load_rust_native` は、本体を `lexer_kit_core::decode_program` で読み込み、RustHandle を `CompiledProgram` の隠れたインスタンス変数に格納します。
`method!` が作るトランポリンは、Rustの `Result` の `Err` をRubyの例外にし、panic を `LexerKit::InternalError` にします。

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
  # Tokenオブジェクト生成なし
end
```

拡張の `each_rust_native` が、トークンを集め終えてからブロックを呼びます:

```rust
let tokens = lex(ruby, &handle.data().prog, bytes)?;
drop(handle);
for (token_id, start, length) in tokens {
    let vals = [
        u32::from(token_id).into_value(ruby)?,
        start.into_value(ruby)?,
        length.into_value(ruby)?,
    ];
    #[cfg_attr(
        dylint_lib = "nupur_lints",
        allow(runs_callers_ruby, reason = "lowlevel_each's block, called for each token")
    )]
    nupur::rb::method::yield_values(ruby, vals)?;
}
```

- Nupur の `yield_values`（`rb_yield_values2`）は、値を別々の引数として渡します。3つの引数を持つ lambda も受け付けます。
- ブロックの中の例外、`break`、`throw` は `Err` として返り、Rustの値を解放してから送出されます。`longjmp` が Rust のフレームを飛び越えることはありません。
- ブロックを呼ぶ間、拡張は文字列のバイト列も RustHandle のデータも借りていません。ブロックの中で字句解析し直しても、`load_rust_native` で読み込み直してもかまいません。
- 拡張がブロック以外のRubyのコードを実行することはありません。ブロックを呼ぶ箇所は lint の `runs_callers_ruby` の `allow` として明示します。

`tokenize` はブロックを使いません。
`lex_rust_native` がトークンを一つの平坦な配列 `[token_id, start, len, token_id, start, len, ...]` で返し、Ruby側がそこから直接 Token を作ります。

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
/// `CompiledProgram#create_rust_stream(input)`: a `LexStream` over the tokens of `input`.
fn create_rust_stream(ruby: &Ruby, this: Value, input: Value) -> Result<Value, Error> {
    let input = string_arg(input)?;
    let handle = program_handle(ruby, this)?;
    fast_stream::create(ruby, &handle.data().prog, input)
}
```

プログラムは引数で `fast_stream::create` に渡します。
LexStream はトークンを作るときに集め終えるので、作った後はプログラムを参照しません。

### 2.4 Rubyから見たライフサイクルと注意点

```
1. CompiledProgram生成
   └─ load_native!() で RustHandle をインスタンス変数に格納

2. stream() 呼び出し
   ├─ create_rust_stream() で LexStream 生成
   │   └─ RustHandle のプログラムを引数で渡す
   └─ Runner でラップして返却

3. トークン処理
   └─ Runner → LexStream → TokenBuffer

4. GC
   ├─ Runner が解放 → @stream (LexStream) 参照消失
   ├─ LexStream が解放 → TokenBuffer (Vec) 解放、入力文字列のスロットも外れる
   └─ CompiledProgram が解放 → RustHandle 解放
```

**注意点:**

1. **インスタンス変数**: RustHandleは `__lkt_rust__`（`@` で始まらない名前）で格納され、Rubyからは直接アクセスできません。
2. **入力文字列**: LexStream は入力文字列をスロットに持ち、GCから守ります。作った後に入力文字列を変更すると、トークンの位置は変更前の内容を指したままになります。
3. **GVL**: 64 KiB 以上の入力は、コピーしてから GVL を解放して字句解析します（10.4節）。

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

        // 無限ループ検出（入力を消費しないまま実行した命令の数）
        if step_count > MAX_STEPS_PER_TOKEN {
            vm.error = Some("step limit exceeded: ...");
            return StepResult::Halt;
        }

        // HALT命令（正常な終了）
        if instr.opcode == OP_HALT {
            return StepResult::Halt;
        }

        // オペコード実行
        let mark = vm.mark;
        let (result, emit) = opcodes::execute(vm, instr.opcode, instr.arg());

        match result {
            VmResult::Emit => {
                if let Some(emit_result) = emit {
                    return StepResult::Emit(emit_result);
                }
            }
            // HALT 以外の停止はすべて誤り
            VmResult::Halt => {
                if vm.error.is_none() {
                    vm.error = Some("invalid program: ...");
                }
                return StepResult::Halt;
            }
            // 読み飛ばしで入力を消費したら、数え直す
            VmResult::Continue => {
                if vm.mark != mark {
                    step_count = 0;
                }
            }
        }
    }

    StepResult::Halt
}
```

`collect_tokens` は `vm.error` が入っていれば `Err` を返し、それまでに集めたトークンは捨てます。
拡張はこれを `LexerKit::VMError` にします。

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
│     │        pos - mark)   失敗時のジャンプ先               │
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

### 5.1 オペコード一覧（25個）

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
| | `OP_CLEAR_BEST` | 0x49 | 最良マッチクリア |
| | `OP_COMMIT_BEST` | 0x4C | 最良マッチ確定 |
| | `OP_SET_MATCH` | 0x4D | SET_ORDER + SET_IP |
| | `OP_LITERAL_TRIE_COMMIT` | 0x4E | CLEAR + TRIE + COMMIT |
| | `OP_EMIT_SKIP_AND_JUMP` | 0x4F | スキップ+ジャンプ |
| **制御** | `OP_HALT` | 0xFF | 実行停止 |

### 5.2 統合オペコードと最適化

頻出パターンを1命令で実行する統合オペコード:

| 統合オペコード | 等価な命令列 |
|---------------|-------------|
| `DFA_RUN_IF_MATCH` | `DFA_RUN` + 失敗時のジャンプ |
| `EMIT_AND_JUMP` | `EMIT` + `JUMP` |
| `EMIT_SKIP_AND_JUMP` | `EMIT_SKIP` + `JUMP` |
| `MATCH_LITERAL_OR_JUMP` | `MATCH_LITERAL` + 失敗時のジャンプ |
| `SET_MATCH` | マッチの順序とアクションの命令位置の設定 |
| `LITERAL_TRIE_COMMIT` | `CLEAR_BEST` + `LITERAL_TRIE_RUN` + `COMMIT_BEST` |

**PackedArg形式:**
```rust
// DFA_RUN_IF_MATCH: dfa_id (10bit) + fail_target (14bit)
let packed = PackedArg::from_u32(arg);
let dfa_id = packed.upper as usize;
let fail_target = packed.lower;
```

### 5.3 削除したオペコード

`JUMP_IF_FAIL`（0x23）、`SET_MATCH_ORDER`（0x47）、`SET_MATCH_IP`（0x48）、`UPDATE_BEST`（0x4A）、`RESET_POS`（0x4B）は、統合オペコードに置き換えて削除しました。
これらの値を持つ命令は未知のオペコードとして扱い、VM はエラーで停止します。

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
1. **Rubyオブジェクト生成ゼロ**: トークン情報は整数か nil で返す
2. **境界越え最小化**: トークンは作成時にまとめて集め、各メソッドはバッファを読むだけにする
3. **Rubyの値を持たないペイロード**: Rubyの値は Nupur のスロットに置き、GCのマークを書かない

LexStream は、スロットを1つ持つ Nupur の `TypedType` です:

```rust
pub(crate) struct StreamBox {
    /// Borrowed only inside one method, which runs no Ruby code meanwhile.
    buffer: RefCell<TokenBuffer>,
    /// The buffer's heap bytes, fixed when it is made: what `memsize` reports, read in the GC.
    heap_bytes: usize,
}

/// Slot 0 is the input String.
static STREAM: TypedType<StreamBox, 1> = TypedType::base(c"LexerKit::LexStream");
```

- スロット0は入力文字列です。`#input` はスロットから返し、GCはスロットをマークします。
- Nupur はペイロードを共有参照（`&StreamBox`）でしか貸さないので、`advance` が動かす位置は `RefCell` の中に置きます。借用は一つのメソッドの中で終わり、その間にRubyのコードは走らないので、借用が重なることはありません。
- `memsize` はGCの中で呼ばれるので、作成時に記録した `heap_bytes` を返し、`RefCell` を借りません。

各メソッドは、受け取った値が LexStream であることを `STREAM.check` で確かめてからバッファを読みます:

```rust
/// `#token_id`: the current token's ID, or nil at the end.
fn token_id(_: &Ruby, this: Value) -> Result<Option<i32>, Error> {
    Ok(position(stream(this)?.data().buffer.borrow().token_id()))
}
```

以前の実装は、型の確認をせずに rb-sys で TypedData のポインタを直接読んでいました。
今の実装は、メソッドごとに型を確かめる費用を払う代わりに、別のクラスのオブジェクトを渡されても未定義動作になりません。

### 7.2 TokenBuffer（Vecベース）

`TokenBuffer` は `lexer_kit_core`（`crates/lexer_kit_core/src/token_buffer.rs`）にあり、Rubyに依存しません。

```rust
pub struct TokenBuffer {
    /// Flat array: [token_id, start, len] * count
    data: Vec<i32>,
    /// Number of tokens (data.len() / 3)
    count: usize,
    /// Current position
    index: usize,
}

impl TokenBuffer {
    /// Create from collected tokens
    pub fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        let count = tokens.len();
        let mut data = Vec::with_capacity(count * STRIDE);

        for (token_id, start, length) in tokens {
            if start > i32::MAX as usize || length > i32::MAX as usize {
                return Err("token position exceeds maximum value (input too large)");
            }
            data.push(token_id as i32);
            data.push(start as i32);
            data.push(length as i32);
        }

        Ok(Self {
            data,
            count,
            index: 0,
        })
    }

    #[inline(always)]
    pub fn token_id(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE]
        }
    }
    // ...
}
```

メモリ管理はVecに任せ、unsafe なコードはありません。
範囲の外を読むと `-1` を返し、拡張はそれを nil にします。

### 7.3 プログラムの受け渡し

LexStream の作成は `CompiledProgram#create_rust_stream` だけが行い、プログラムは引数で渡します:

```rust
/// A stream over the tokens `prog` finds in `input`.
pub(crate) fn create(ruby: &Ruby, prog: &CompiledProgram, input: RString) -> Result<Value, Error> {
    let tokens = crate::lex(ruby, prog, input)?;
    let buffer =
        TokenBuffer::from_tokens(tokens).map_err(|e| Error::new(Builtin::RuntimeError, e))?;
    let birth = Birth {
        klass: STREAM_CLASS.defined(ruby)?,
        data: StreamBox {
            heap_bytes: buffer.heap_bytes(),
            buffer: RefCell::new(buffer),
        },
        roots: [input],
    };
    Ok(STREAM.wrap(ruby, birth)?.value())
}
```

以前は、magnus で書いた部分と rb-sys で書いた部分のあいだでプログラムをスレッドローカル変数で受け渡し、`LexStream.create` を Ruby のメソッドとして呼んでいました。
両方を Nupur で書いたので、この受け渡しはなくなりました。
`LexStream.create` もなくなり、LexStream はアロケータを持たないので `LexStream.new` もできません。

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

  # 行と列は Rust（lexer_kit_core::position::LineMap）で求める
  def line_col
    @stream.line_col(@column_unit)
  end
end
```

**遅延評価の活用:**
- `@source` は `make_token` の初回呼び出しで生成。エラーがない場合、`make_token` を呼ばなければSourceは生成されない
- 行の始まりの表（`LineMap`）は、`line_col`、`line_col_at` の初回呼び出しで、Rust で作る。`:char` の列は、直前に求めた位置から数え進めるので、トークンを順に読めば、長い行でも全体で入力の長さに比例する時間で済む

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

本体は `lexer_kit_core::decode_program`（`format.rs`）で読み込みます。
読み込みは構造を検査し、誤りを `DecodeError`（見つけた位置と理由）で返します:

- 各セクションの長さが入力に収まり、セクションをちょうど読み切ること
- 入力が本体の終わりで終わること（末尾の余分なバイトは誤り）
- `modes` の名前が `mode_names` と同じ順序で並ぶこと（モードの番号の食い違いは誤り）
- 版が 5 であること（版 3 と版 4 の成果物は、Ruby 側も読まない）

命令の引数（ジャンプ先、表の番号）は読み込みの時点では検査しません。
VM が実行時に検査します。

拡張は `DecodeError` を `LexerKit::InvalidBinaryError` にします:

```rust
let binary = string_arg(binary)?;
// A closure, not the function: nupur_lints checks what a body lent the bytes calls.
#[allow(clippy::redundant_closure)]
let prog = binary
    .with_bytes(|bytes| lexer_kit_core::decode_program(bytes))
    .map_err(|e| Error::new(&INVALID_BINARY, format_args!("{e}")))?;
```

### 8.3 Ruby側への例外伝播

拡張の関数は `Result<_, nupur::rb::Error>` を返します。
`method!` が作るトランポリンが `Err` をRubyの例外として送出します:

```rust
// Result<T, &'static str> → Ruby例外（VM_ERROR は init で LexerKit::VMError を入れた RbConst）
tokens.map_err(|e| Error::new(&VM_ERROR, e))
```

| 状況 | Rubyの例外 |
|------|-----------|
| VM実行エラー（モードスタックオーバーフロー、命令数の上限など） | `LexerKit::VMError` |
| 本体の読み込みの誤り | `LexerKit::InvalidBinaryError`（`invalid program binary at byte N: ...`） |
| String 以外の引数 | `TypeError`（`to_str` による変換はしない） |
| 拡張の中の panic | `LexerKit::InternalError`（`Exception` の子） |

`LexerKit::InternalError` は `StandardError` の子ではないので、`rescue => e` では捕まりません。
panic は拡張の不具合なので、通常の誤りとして処理されないようにしています。

Ruby側での捕捉:
```ruby
begin
  program.stream(input)
rescue LexerKit::VMError => e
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
impl TokenBuffer {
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

`tokenize` には、拡張がトークンを一つの平坦な配列で返します。
Rubyの整数は即値（Fixnum）なので、配列を作る費用は配列一つ分の確保と、値の書き込みだけです。
拡張は値を64トークン分ずつ `ary_cat` で配列に足します。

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

### 10.4 GVLの解放

64 KiB 以上の入力は、コピーしてから GVL を解放して字句解析します。
その間、ほかのRubyのスレッドが動けます:

```rust
let tokens = if input.len() < GVL_RELEASE_MIN_BYTES {
    input.with_bytes(|bytes| vm::collect_tokens(prog, bytes))
} else {
    // A copy, not a loan: with the GVL released, another thread could change the String.
    let bytes = nupur::string::read_bytes(input)?;
    nupur::gvl::without_gvl(ruby, move || vm::collect_tokens(prog, &bytes))?
};
```

- 短い入力は、コピーせずに `with_bytes` で読みます。GVL を手放して取り戻す費用が、字句解析の費用を上回るからです。
- 長い入力をコピーするのは、GVL を解放している間に、ほかのスレッドが文字列を変更できるからです。文字列をロックする方法（`with_locked_bytes`）もありますが、呼び出し側の文字列への変更が `RuntimeError` になるので採っていません。
- `with_bytes` と `without_gvl` に渡すクロージャは `Send` でなければなりません。Rubyの値も GVL のトークン（`&Ruby`）も `Send` ではないので、クロージャの中ではRubyのコードを実行できません。型で表せない残りの規則は、Nupur の `nupur_lints`（`rake nupur:lint`）が検査します。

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
| TokenBuffer | 10 | 配列アクセス、境界チェック、メモリ解放 |
| DFA | 4 | 空DFA、空入力、マッチ/非マッチ |
| scan_until/match_literal | 6 | エスケープ処理、デリミタ検索 |
| Trie | 5 | 不正データ、空入力、最長一致 |
| VM | 6 | 空プログラム、モードスタック、キーワード |
| ストレステスト | 2 | 大量トークン、大量配列アクセス |

### 11.3 回帰テストの観点

1. **バイナリ互換性**: 旧バージョンの.lkb1ファイルが正しくロードできるか
2. **エッジケース**: 空入力、巨大入力、不正なバイトコード
3. **並行実行**: GVL を解放した字句解析を複数のスレッドで同時に行う（`spec/native_boundary_spec.rb`）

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

## 付録A: ファイル一覧

| ファイル | 行数目安 | 責務 |
|----------|---------|------|
| `ext/lexer_kit_rust/src/lib.rs` | 230 | Rubyエントリポイント、RustHandle、RustNative |
| `ext/lexer_kit_rust/src/fast_stream.rs` | 130 | LexStreamクラス |
| `crates/lexer_kit_core/src/format.rs` | 600 | 本体の読み込み |
| `crates/lexer_kit_core/src/types.rs` | 320 | データ構造定義 |
| `crates/lexer_kit_core/src/opcodes.rs` | 1060 | オペコードハンドラ |
| `crates/lexer_kit_core/src/vm.rs` | 380 | VM実行ループ |
| `crates/lexer_kit_core/src/dfa.rs` | 440 | DFA/scan_until実装 |
| `crates/lexer_kit_core/src/trie.rs` | 240 | Trie実装 |
| `crates/lexer_kit_core/src/token_buffer.rs` | 130 | トークンバッファ |
| `crates/lexer_kit_core/src/safety_test.rs` | 500 | Miriテスト |
