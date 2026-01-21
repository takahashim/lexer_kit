# 第10章: 実践：コードを読んでみよう

[← 第9章](./09-patterns.md) | [目次](./README.md) | [付録 →](./appendix.md)

---

## この章で学ぶこと

- LexerKitのソースコードを読む順序
- 各ファイルの役割と読み方
- 実際にコードを追ってみる
- 次のステップ

---

## 10.1 推奨する読解順序

LexerKitのRustコードを理解するために、以下の順序で読むことをお勧めします:

```
1. lib.rs (50行程度)
   └─ エントリポイント、モジュール構成を把握

2. types.rs (320行程度)
   └─ VmState, CompiledProgram などデータ構造を理解

3. vm.rs (270行程度)
   └─ step(), collect_tokens() の実行フローを追う

4. opcodes.rs (750行程度、主要部分のみ)
   └─ OP_DFA_RUN, OP_EMIT などの動作を理解

5. fast_stream.rs (480行程度)
   └─ Ruby連携、rb-sysの使い方を学ぶ
```

---

## 10.2 lib.rs を読む

### ファイルの目的

`lib.rs` はクレートのエントリポイントです。以下を行います:
- モジュール宣言
- RustHandleクラスの定義
- Rubyへの公開

### 読むべきポイント

```rust
// モジュール構成を確認
mod deserializer;
mod dfa;
mod fast_stream;
mod opcodes;
mod trie;
mod types;
mod vm;
```

→ これらのファイルが存在することがわかります。

```rust
// RustHandle: コンパイル済みプログラムを保持
#[magnus::wrap(class = "LexerKit::IR::RustHandle", free_immediately, size)]
struct RustHandle {
    prog: RefCell<CompiledProgram>,
}
```

→ magnus の `#[wrap]` マクロでRubyクラスを定義しています。

```rust
// init関数: Rubyに公開するエントリポイント
#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // モジュール定義
    let lexer_kit = ruby.define_module("LexerKit")?;
    let ir = lexer_kit.define_module("IR")?;

    // クラスとメソッドの定義
    let rust_handle = ir.define_class("RustHandle", ruby.class_object())?;
    rust_handle.define_method("lex_native", method!(RustHandle::lex_native, 1))?;
    // ...
}
```

→ RubyのモジュールやクラスをRustから定義しています。

---

## 10.3 types.rs を読む

### ファイルの目的

データ構造の定義。VM の状態やプログラム構造を定義します。

### 重要な構造体

**VmState: VM実行時の状態**

```rust
pub struct VmState<'a> {
    // 参照（不変）
    pub prog: &'a CompiledProgram,
    pub bytes: &'a [u8],

    // 状態（可変）
    pub pos: usize,           // 現在の入力位置
    pub mark: usize,          // トークン開始位置
    pub ip: u32,              // 命令ポインタ
    pub failed: bool,         // 直前のマッチが失敗したか
    // ...
}
```

**Instruction: 1命令の構造**

```rust
pub struct Instruction {
    pub opcode: u8,    // オペコード
    pub arg_hi: u8,    // 引数（上位バイト）
    pub arg_mid: u8,   // 引数（中間バイト）
    pub arg_lo: u8,    // 引数（下位バイト）
}
```

→ 4バイト固定長の命令フォーマット。

**CompiledProgram: コンパイル済みプログラム全体**

```rust
pub struct CompiledProgram {
    pub instructions: Vec<Instruction>,
    pub dfa_tables: Vec<DfaTable>,
    pub tries: Vec<TrieTable>,
    pub modes: Vec<Mode>,
    pub token_names: Vec<String>,
    // ...
}
```

---

## 10.4 vm.rs を読む

### ファイルの目的

VM の実行エンジン。命令を解釈してトークンを生成します。

### 主要な関数

**step(): 1トークン分の実行**

```rust
pub fn step(vm: &mut VmState) -> StepResult {
    // 命令ループ
    while (vm.ip as usize) < vm.prog.instructions.len() {
        let instr = &vm.prog.instructions[vm.ip as usize];
        let opcode = instr.opcode;
        let arg = instr.arg();

        // オペコード実行
        let (result, emit) = opcodes::execute(vm, opcode, arg);

        // 結果処理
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

**collect_tokens(): 全トークンを収集**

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
                if emit.length > 0 && is_valid_token_id(emit.token_id) {
                    tokens.push((emit.token_id, emit.start, emit.length));
                }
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

---

## 10.5 opcodes.rs を読む（抜粋）

### ファイルの目的

32種類のオペコードの実装。各オペコードがVMの状態をどう変更するかを定義。

### 主要なオペコード

**OP_MARK: トークン開始位置を記録**

```rust
OP_MARK => {
    vm.mark = vm.pos;  // 現在位置を記録
    vm.ip += 1;
    (VmResult::Continue, None)
}
```

**OP_DFA_RUN: DFA を実行**

```rust
OP_DFA_RUN => {
    let dfa = &vm.prog.dfa_tables[arg as usize];
    let bytes = vm.remaining_bytes();

    if let Some(m) = dfa.run(bytes) {
        // マッチ成功
        vm.pos += m.length;
        vm.last_match_len = m.length;
        vm.last_token_id = m.token_id;
        vm.failed = false;
    } else {
        // マッチ失敗
        vm.failed = true;
    }
    vm.ip += 1;
    (VmResult::Continue, None)
}
```

**OP_EMIT: トークンを発行**

```rust
OP_EMIT => {
    let token_id = arg as u16;
    let start = vm.mark;
    let length = vm.pos - vm.mark;

    vm.ip += 1;
    (VmResult::Emit, Some(EmitResult { token_id, start, length }))
}
```

**OP_JUMP_IF_FAIL: 条件分岐**

```rust
OP_JUMP_IF_FAIL => {
    if vm.failed {
        vm.ip = arg;  // ジャンプ
    } else {
        vm.ip += 1;   // 次の命令へ
    }
    (VmResult::Continue, None)
}
```

---

## 10.6 fast_stream.rs を読む

### ファイルの目的

LexStream クラスの実装。Ruby-Rust 間の高速なストリーミングインターフェース。

### 注目ポイント

**rb-sys による低レベル実装**

```rust
// クラス定義
pub fn init_lex_stream() {
    unsafe {
        // LexerKit::LexStream クラスを定義
        let class = rb_sys::rb_define_class_under(
            rb_sys::rb_const_get(rb_sys::rb_cObject,
                rb_sys::rb_intern(c"LexerKit".as_ptr())),
            c"LexStream".as_ptr(),
            rb_sys::rb_cObject,
        );

        // メソッドを定義
        rb_sys::rb_define_method(class, c"eof?".as_ptr(),
            lex_stream_eof as _, 0);
        rb_sys::rb_define_method(class, c"advance".as_ptr(),
            lex_stream_advance as _, 0);
        // ...
    }
}
```

**トークンバッファの構造**

```rust
struct LexStreamData {
    buffer: FastTokenBuffer,    // トークンデータ
    current_index: usize,       // 現在位置
    token_count: usize,         // トークン数
    done: bool,                 // 終了フラグ
}
```

→ Ruby境界をまたがずにRust内でトークンをバッファリング。

---

## 10.7 実際に追ってみよう

### シナリオ: "hello" を字句解析

1. **Ruby側**
   ```ruby
   stream = program.stream("hello")
   ```

2. **lib.rs**: `create_rust_stream` が呼ばれる

3. **fast_stream.rs**: `lex_stream_init` が実行
   - 入力をインスタンス変数に保存
   - `collect_tokens_to_buffer` で全トークンを収集

4. **vm.rs**: `collect_tokens` が実行
   - VmState を初期化
   - `step` をループ実行

5. **opcodes.rs**: 各オペコードを実行
   - OP_MARK で位置記録
   - OP_DFA_RUN でマッチ
   - OP_EMIT でトークン発行

6. **fast_stream.rs**: トークンをバッファに格納

7. **Ruby側**: `stream.eof?`, `stream.advance` でアクセス

---

## 10.8 次のステップ

### さらに学ぶには

1. **The Rust Programming Language**
   - https://doc.rust-lang.org/book/
   - 公式チュートリアル、無料で完全版

2. **Rust by Example**
   - https://doc.rust-lang.org/rust-by-example/
   - 例題ベースで学べる

3. **magnus ドキュメント**
   - https://docs.rs/magnus/
   - Ruby拡張の書き方

### 試してみること

1. **テストを実行**
   ```bash
   cd ext/lexer_kit_rust
   cargo test
   ```

2. **コードを変更してみる**
   - オペコードに println! を追加して実行を追跡
   - 新しいヘルパー関数を追加

3. **ベンチマークを実行**
   ```bash
   bundle exec ruby benchmark/lex_stream_benchmark.rb
   ```

---

## 10.9 この章のまとめ

✅ **読解順序**
- lib.rs → types.rs → vm.rs → opcodes.rs → fast_stream.rs
- エントリポイントから始めて、呼び出し順に読む

✅ **各ファイルの役割**
- lib.rs: Ruby連携の定義
- types.rs: データ構造
- vm.rs: 実行エンジン
- opcodes.rs: 命令実装
- fast_stream.rs: ストリーミングAPI

✅ **実践的なアプローチ**
- テストを実行して動作を確認
- println! を追加してトレース
- 小さな変更から始める

---

## お疲れさまでした！

このチュートリアルを通じて、以下ができるようになったはずです:

- ✅ Rustの基本構文を読める
- ✅ 所有権と借用を理解できる
- ✅ LexerKitのコードを追える
- ✅ 必要に応じてコードを修正できる

質問や改善提案があれば、Issue や PR をお待ちしています！

---

[← 第9章](./09-patterns.md) | [目次](./README.md) | [付録: Rust構文早見表 →](./appendix.md)
