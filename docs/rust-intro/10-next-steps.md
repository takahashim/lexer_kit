# 第10章: 実践：LexerKitのコードを読んでみよう

[← 第9章](./09-patterns.md) | [目次](./README.md) | [付録 →](./appendix.md)

---

これまでの章でRustの主要な概念を学び、LexerKitのコードパターンをいくつか見てきました。この章では、実際にLexerKitのRustコードベース全体を、これまで学んだ知識を使って読み解くための具体的なガイドを提供します。

このガイドは、数千行に及ぶ実際のプロジェクトコードを、効率的に理解し、さらには自分で拡張するための足がかりとなるでしょう。

## この章で学ぶこと

- LexerKitのソースコードを効果的に読むための推奨順序
- 各主要ファイルの役割と、コードを読む際の具体的なポイント
- 特定のシナリオを通して、コードの実行フローを追う実践的な練習
- Rust学習とLexerKitへの貢献のための次のステップ

---

## 10.1 LexerKitのRustコードを読む推奨順序

LexerKitのようなプロジェクトのコードを読む際、どこから手をつけていいか迷うことがあります。以下の順序でファイルを読み進めることで、全体の構造から詳細へと効率的に理解を深めることができます。

1.  **`lib.rs` (2つ。`crates/lexer_kit_core/src/lib.rs` が約20行、`ext/lexer_kit_rust/src/lib.rs` が約180行)**:
    - **目的**: 前者は字句解析VMのクレート `lexer_kit_core` のエントリポイントで、モジュール構成を定義しています。
      後者はRubyの拡張ライブラリのエントリポイントで、Rubyに公開するクラスとメソッドを定義しています。
    - **読むべき理由**: クレートがどのモジュールで構成されているか、そしてRubyに対してどのような機能を提供しているかの全体像を把握できます（第6章、第8章参照）。
2.  **`types.rs` (約320行)**:
    - **目的**: VMの状態 (`VmState`) や、コンパイルされた字句解析プログラムの構造 (`CompiledProgram`, `Instruction`) など、プロジェクト全体で使われる主要なデータ構造を定義しています。
    - **読むべき理由**: ロジックを理解する前に、そのロジックが操作するデータ構造を把握しておくことが重要です（第9章参照）。
3.  **`vm.rs` (約270行)**:
    - **目的**: 字句解析VMの実行エンジンです。命令を解釈し、トークンを生成する主要なロジックが含まれています。
    - **読むべき理由**: `step()` や `collect_tokens()` の実装を通して、VMのメインループやトークン収集のフロー、および状態管理がどのように行われているかを理解できます（第9章参照）。
4.  **`opcodes.rs` (約1060行、主要部分のみ)**:
    - **目的**: 各オペコード（VM命令）が具体的な処理としてどのように実装されているかを定義しています。
    - **読むべき理由**: `match` 式によるオペコードのディスパッチと、それぞれの命令がVMの状態にどのような影響を与えるかを詳細に学ぶことができます（第9章参照）。
5.  **`fast_stream.rs` (約130行)**:
    - **目的**: LexerKitがRubyに対して提供する、先読み付きのストリーミングインターフェース (`LexStream`) の実装です。
      Nupurを通して、Rustの構造体をRubyのオブジェクトとして公開しています。
    - **読むべき理由**: Rubyオブジェクトの中にRustのデータを持たせる方法と、GCに見せたいRubyの値をスロットに入れる方法を学ぶ実践的な例となります（第8章参照）。

---

## 10.2 `lib.rs` を読んでクレートの全体像を把握する

### ファイルの目的

`lib.rs` はライブラリクレートの**エントリポイント**です。
LexerKitには `lib.rs` が2つあります。
`crates/lexer_kit_core/src/lib.rs` は字句解析VMのクレートのモジュールツリーを構築し、`ext/lexer_kit_rust/src/lib.rs` はRuby側から見たLexerKitの「顔」となるクラスとメソッドを定義します。
`lexer_kit_core` はRubyに依存しないので、Rubyと関わるコードはすべて後者の拡張ライブラリの側にあります。

### 読むべきポイント

1.  **モジュール宣言 (`mod ...;`)**:

    ```rust
    // crates/lexer_kit_core/src/lib.rs より
    pub mod dfa;
    pub mod format;
    pub mod opcodes;
    pub mod token_buffer;
    pub mod trie;
    pub mod types;
    pub mod vm;

    #[cfg(test)]
    mod safety_test;

    pub use format::{decode_program, DecodeError};
    pub use token_buffer::TokenBuffer;
    ```

    → ここで `mod` キーワードが使われている各ファイルが、クレートの論理的なモジュールツリーの枝葉になっていることが分かります（第6章参照）。
    `format` はRuby側の `IR::Serializer` が作るバイナリを `CompiledProgram` に戻す `decode_program` を、`token_buffer` は `LexStream` が使う `TokenBuffer` を定義しています。
    拡張ライブラリの `ext/lexer_kit_rust/src/lib.rs` で宣言しているモジュールは `mod fast_stream;` の1つだけです。

2.  **`RustHandle` の中身の定義**:

    ```rust
    // ext/lexer_kit_rust/src/lib.rs より
    /// A program decoded from its binary.
    pub(crate) struct ProgramBox {
        prog: CompiledProgram,
    }

    impl Payload for ProgramBox {}

    static PROGRAM: TypedType<ProgramBox> = TypedType::base(c"LexerKit::IR::RustHandle");
    static PROGRAM_CLASS: RbConst<DataClass> = RbConst::new();
    ```

    → Nupurの `Payload` と `TypedType` を使って、Rustの構造体 `ProgramBox` を `LexerKit::IR::RustHandle` クラスのRubyオブジェクトに入れられるようにしています（第8章参照）。
    `RustHandle` は `load_rust_native` で作られ、`CompiledProgram` の隠しインスタンス変数 `__lkt_rust__` に保持されます。

3.  **`init` 関数と `Init_lexer_kit_rust`**:

    ```rust
    // ext/lexer_kit_rust/src/lib.rs より
    fn init(ruby: &Ruby) -> Result<(), Error> {
        let lexer_kit = ruby.define_module("LexerKit")?;
        let internal = lexer_kit.define_error("InternalError", ruby.exception_exception())?;
        nupur::rb::error::INTERNAL_ERROR.set(internal)?;

        let ir = lexer_kit.define_module("IR")?;
        let handle = ir.define_data_class(ruby, "RustHandle", None)?;
        PROGRAM_CLASS.set(handle)?;

        // Included into CompiledProgram, defined in Ruby before the extension is loaded.
        let rust_native = ir.define_module("RustNative")?;
        rust_native.define_method("load_rust_native", method!(load_rust_native, 1))?;
        rust_native.define_method("rust_native_loaded?", method!(rust_native_loaded, 0))?;
        rust_native.define_method("lex_rust_native", method!(lex_rust_native, 1))?;
        rust_native.define_method("each_rust_native", method!(each_rust_native, 1))?;
        rust_native.define_method("create_rust_stream", method!(create_rust_stream, 1))?;
        // ...（RustNative を CompiledProgram に include する）

        fast_stream::init(ruby, lexer_kit)?;
        Ok(())
    }

    #[no_mangle]
    #[allow(non_snake_case)]
    pub extern "C" fn Init_lexer_kit_rust() {
        // SAFETY: Ruby calls `Init_lexer_kit_rust` on its thread, with the GVL held.
        unsafe { nupur::rb::method::run_init(check, init) };
    }
    ```

    → ここがRubyとRustの連携の起点です。
    Ruby側で `require 'lexer_kit'` して拡張ライブラリが読み込まれると、Rubyが `Init_lexer_kit_rust` を呼びます。
    この関数は、実行中のRubyを確かめる `check` と、クラスやメソッドを定義する `init` を、Nupurの `run_init` に渡すだけです。
    `init` は、panicの変換先になる `LexerKit::InternalError`、`RustHandle` クラス、`CompiledProgram` に include される `RustNative` モジュール、そして `fast_stream::init` で `LexStream` クラスを定義します（第8章参照）。

---

## 10.3 `types.rs` を読んで主要なデータ構造を理解する

### ファイルの目的

`types.rs` は、字句解析VMが動作するために必要な**全てのデータ構造**を定義しています。VMの状態、命令のフォーマット、コンパイル済みプログラムの全体像などがここに集約されています。

### 重要なデータ構造と読むべきポイント

1.  **`VmState<'a>`: VM実行時の状態**

    ```rust
    pub struct VmState<'a> {
        // `VmState` はこれらのデータへの参照を「借用」している（第3章、第9章参照）
        pub prog: &'a CompiledProgram, // コンパイル済みプログラム全体への参照
        pub bytes: &'a [u8],           // 解析対象の入力バイト列への参照

        // VM自体が所有し、実行中に変化する状態（第9章参照）
        pub pos: usize,              // 現在の入力位置
        pub mark: usize,             // 現在のトークンの開始位置
        pub ip: u32,                 // 命令ポインタ
        pub failed: bool,            // 直前のマッチが失敗したかどうか
        pub last_match_len: usize,   // 最後にマッチした長さ
        pub mode: u16,               // 現在のモード
        pub mode_stack: [u16; MAX_MODE_STACK], // モードスタック（固定サイズ配列）
        // ... 他にも best_match_*, pending_token_id など
    }
    ```

    → `VmState` がライフタイムパラメータ `'a` を持ち、`CompiledProgram` と `bytes` を**不変参照として借用**している点が重要です。これにより、VMはこれらのデータ自身を所有せず、安全かつ効率的にアクセスできます。VMが所有する他のフィールドは、実行中に頻繁に更新される**可変な状態**です。なお、`mode_stack` は `Vec` ではなく固定サイズ配列で、スタックオーバーフローを防ぎつつヒープ割り当てを避けています。

2.  **`Instruction`**: 1命令の構造

    ```rust
    pub struct Instruction {
        pub opcode: u8,    // オペコード（命令の種類）
        pub arg_hi: u8,    // 引数（上位バイト）
        pub arg_mid: u8,   // 引数（中間バイト）
        pub arg_lo: u8,    // 引数（下位バイト）
    }
    ```

    → 4つの `u8` フィールドからなる**4バイト固定長のコンパクトな命令フォーマット**です。`arg_hi`, `arg_mid`, `arg_lo` を組み合わせて最大24ビットの引数 (`u32`) を表現します。このように固定長の構造体は、VMの命令フェッチを高速化するのに役立ちます（第7章参照）。

3.  **`CompiledProgram`**: コンパイル済みプログラム全体

    ```rust
    pub struct CompiledProgram {
        pub instructions: Vec<Instruction>, // 実行される命令のリスト
        pub dfa_tables: Vec<DfaTable>,      // DFA（決定性有限オートマトン）のテーブル群
        pub jump_tables: Vec<JumpTable>,    // ジャンプテーブル（256エントリの高速ルックアップ）
        pub keyword_tables: Vec<KeywordTable>, // キーワードテーブル（予約語検索用）
        pub constant_pool: ConstantPool,    // 定数プール（リテラル文字列など）
        pub modes: Vec<Mode>,               // 字句解析モードの定義
        pub default_mode_offset: u32,       // デフォルトモードの開始位置
    }
    ```

    → `CompiledProgram` は字句解析VMが実行するために必要なすべての「静的な」データを所有しています（`Vec` など、自身がデータを所有する型で構成されています）。`VmState` から参照される `prog` はこの `CompiledProgram` を指します。なお、トークン名（`token_names`）はRuby側で管理されており、Rust側には含まれません。

---

## 10.4 `vm.rs` を読んでVMの実行エンジンを理解する

### ファイルの目的

`vm.rs` には、字句解析VMの「脳」とも言える**実行エンジン**が実装されています。`types.rs` で定義された `Instruction` を解釈し、`VmState` を更新しながら、最終的にトークンを生成する主要なロジックが含まれています。

### 主要な関数と読むべきポイント

- **1. `step()`: VMの1ステップ実行**

    ```rust
    pub fn step(vm: &mut VmState) -> StepResult {
        // 命令ポインタ (`vm.ip`) が `CompiledProgram` の命令リスト (`instructions`) の範囲内である限りループ
        while (vm.ip as usize) < vm.prog.instructions.len() {
            let instr = &vm.prog.instructions[vm.ip as usize]; // 現在の命令を取得
            let opcode = instr.opcode;
            let arg = instr.arg();

            // `opcodes::execute` を呼び出してオペコードを実行（第9章参照）
            let (result, emit) = opcodes::execute(vm, opcode, arg);

            // オペコードの実行結果を `match` で処理（第9章参照）
            match result {
                VmResult::Emit => {
                    if let Some(emit_result) = emit {
                        return StepResult::Emit(emit_result); // トークン発行後、早期リターン
                    }
                }
                VmResult::Halt => return StepResult::Halt, // VM停止後、早期リターン
                VmResult::Continue => {} // VM継続、ループの次のイテレーションへ
            }
        }
        StepResult::Halt // 命令リストの終端に達したらVMを停止
    }
    ```

    → この関数はVMのメインループ (`while`) と、オペコードの実行 (`opcodes::execute`)、そしてその結果の処理 (`match`) を行っています。特に、`&mut VmState` を使ってVMの状態を安全に更新している点（第9章参照）に注目してください。

2. **`collect_tokens()`: 全トークンの一括収集**

    ```rust
    pub fn collect_tokens(
        prog: &CompiledProgram, // コンパイル済みプログラムへの不変参照
        bytes: &[u8],           // 入力バイト列への不変参照
    ) -> Result<Vec<(u16, usize, usize)>, &'static str> {
        let mut vm = VmState::new(prog, bytes); // 新しいVM状態を初期化
        let mut tokens = Vec::new();            // 収集したトークンを格納するVec

        loop { // VMが停止するまで `step()` 関数を繰り返し呼び出す
            match step(&mut vm) {
                StepResult::Emit(emit) => {
                    if emit.length > 0 && is_valid_token_id(emit.token_id) {
                        tokens.push((emit.token_id, emit.start, emit.length)); // トークンをVecに追加
                    }
                }
                StepResult::Halt => {
                    if let Some(err) = vm.error {
                        return Err(err); // VMでエラーが発生していたら返す
                    }
                    break; // エラーがなければループを終了
                }
            }
        }
        Ok(tokens) // 収集したトークンのVecを返す
    }
    ```

    → `step()` 関数を繰り返し呼び出し、発行されたトークンを `Vec` に収集しています。Rubyに結果を返す際に、FFI呼び出しのオーバーヘッドを最小限に抑えるための**一括収集パターン**の例です（第9章参照）。

---

## 10.5 `opcodes.rs` を読んでオペコードの振る舞いを理解する

### ファイルの目的

`opcodes.rs` は、字句解析VMが実行する約30種類の**オペコード（命令）**一つ一つの具体的な実装を定義しています。各オペコードが `VmState` をどのように変更し、どのような結果を返すかがここに集約されています。`vm.rs` の `opcodes::execute` 関数で呼び出される、まさにVMの「心臓部」です。

### 主要なオペコードと読むべきポイント

`opcodes::execute` 関数内の `match` 式で、各オペコードの処理が実装されています。

1.  **`OP_MARK`**: トークン開始位置を記録

    ```rust
    OP_MARK => {
        vm.mark = vm.pos;  // 現在の入力位置 (`vm.pos`) を、トークンの開始位置 (`vm.mark`) として記録
        vm.ip += 1;        // 命令ポインタを次の命令へ進める
        (VmResult::Continue, None) // 処理を継続し、トークンは発行しない
    }
    ```

    → `vm.mark` は、次にトークンが発行される際の開始オフセットとして使われます。

2.  **`OP_DFA_RUN`**: DFA (決定性有限オートマトン) を実行

    ```rust
    OP_DFA_RUN => {
        let dfa_idx = arg as usize;
        // 範囲外インデックスはマッチ失敗として扱い、処理を継続
        if dfa_idx >= vm.prog.dfa_tables.len() {
            vm.failed = true;
            vm.last_match_len = 0;
            vm.ip += 1;
            return (VmResult::Continue, None);
        }

        let dfa = &vm.prog.dfa_tables[dfa_idx];
        let bytes = vm.remaining_bytes();

        // DFAを実行し、マッチ結果があれば処理
        // 注意: DfaMatch は length のみを含み、token_id は含まない
        if let Some(m) = dfa.run(bytes) {
            vm.pos += m.length;
            vm.last_match_len = m.length;
            vm.failed = false;
        } else {
            vm.failed = true;
            vm.last_match_len = 0;
        }
        vm.ip += 1;
        (VmResult::Continue, None)
    }
`   ``

    → 字句解析の最も重要な処理の一つで、`dfa.run()` が第9章で解説したバイト列処理パターンを用いてDFAを実行します。範囲外インデックスはVMを停止させず、マッチ失敗として扱います。トークンIDはDFAの結果には含まれず、`OP_EMIT` オペコードの引数として別途指定されます。

3.  **`OP_EMIT`**: トークンを発行

    ```rust
    OP_EMIT => {
        let token_id = arg as u16;         // オペコードの引数がトークンIDとなる
        let start = vm.mark;               // `OP_MARK` で記録された位置
        let length = vm.pos - vm.mark;     // `vm.pos` と `vm.mark` からトークンの長さを算出

        vm.ip += 1;
        // `VmResult::Emit` と共に、発行するトークンの詳細を返す（第9章参照）
        (VmResult::Emit, Some(EmitResult { token_id, start, length }))
    }
    ```

    → VMがトークンを識別した際に呼び出され、`EmitResult` 構造体に必要な情報をまとめて返します。

4.  **`OP_JUMP_IF_EOF`**: 条件分岐（入力の終わりならジャンプ）

    ```rust
    OP_JUMP_IF_EOF => {
        if vm.is_eof() { // 入力を読み終えていれば
            vm.ip = arg;  // `arg` で指定された命令アドレスへジャンプ
        } else {
            vm.ip += 1;   // そうでなければ次の命令へ進む
        }
        (VmResult::Continue, None)
    }
    ```

    → 字句解析のロジックにおいて、パターンマッチの成功/失敗に応じて次に実行する命令を変更するために使われる、基本的な制御フローオペコードです。

---

## 10.6 `fast_stream.rs` を読んでストリーミングの仕組みを探る

### ファイルの目的

`ext/lexer_kit_rust/src/fast_stream.rs` は、LexerKitがRubyに対して提供する **`LexerKit::LexStream` クラスの実装**です。
`LexStream` は1つの入力のトークンを先頭から順に、先読み付きで読み出すオブジェクトです。
トークン名やテキスト、行と桁といった高水準の操作は、Ruby側の `LexerKit::Runner` が受け持ちます。

### 注目すべきポイント

1. **Nupurによるクラスとメソッドの定義**

    ```rust
    pub(crate) fn init(ruby: &Ruby, lexer_kit: RModule) -> Result<(), Error> {
        let class = lexer_kit.define_data_class(ruby, "LexStream", None)?;
        STREAM_CLASS.set(class)?;
        class.define_method("eof?", method!(eof, 0))?;
        class.define_method("advance", method!(advance, 0))?;
        class.define_method("token_id", method!(token_id, 0))?;
        // ...
        class.define_method("peek_token_id", method!(peek_token_id, -1))?;
        class.define_method("peek_start", method!(peek_start, -1))?;
        class.define_method("peek_len", method!(peek_len, -1))?;
        Ok(())
    }
    ```

    → `LexerKit` モジュールの下に `LexStream` クラスを定義し、Rustの関数をRubyのメソッドとして公開しています。
    `method!` の2つ目の引数は引数の個数で、`-1` は可変長（`peek_token_id(n = 1)` のように省略できる引数）を表します。
    `unsafe` はどこにも出てきません（第8章参照）。

2. **トークンバッファとスロット**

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

    → `LexStream` のRubyオブジェクトの中には `StreamBox` が入っています。
    `TokenBuffer` は `lexer_kit_core` の `token_buffer.rs` で定義されていて、Rubyには依存しません。

    ```rust
    // crates/lexer_kit_core/src/token_buffer.rs より
    pub struct TokenBuffer {
        /// Flat array: [token_id, start, len] * count
        data: Vec<i32>,
        /// Number of tokens (data.len() / 3)
        count: usize,
        /// Current position
        index: usize,
    }
    ```

    → 字句解析で得られたトークンは、`LexStream` を作るときに一度にこの `TokenBuffer` に格納されます。
    トークンデータは `[token_id, start, len]` の3要素を1トークンとする平坦な配列として保持され、メモリアクセスの局所性を高めています。

    `StreamBox` はRubyの値を持ちません。
    `LexStream#input` が返す入力文字列は、`TypedType<StreamBox, 1>` が用意する1個のスロットに入っていて、GCのマークはNupurが行います（第8章参照）。

---

## 10.7 実際にコードを追ってみよう

これまで学んだ知識を総動員して、簡単な文字列 `"hello"` を字句解析する際のコードの実行フローを追ってみましょう。

### シナリオ: 文字列 `"hello"` を字句解析する

1.  **Ruby側**:

    ```ruby
    # RubyスクリプトからLexerKit::IR::CompiledProgramのインスタンスを取得し、
    # 文字列 "hello" を渡して字句解析ストリームを開始
    stream = program.stream("hello")
    ```

    → `CompiledProgram#stream` は `ensure_rust_native!` でプログラムがRust側に読み込まれていることを確かめ、`create_rust_stream(input)` を呼びます。
    まだ読み込まれていなければ、`load_rust_native(to_binary)` でプログラムのバイナリをRustに渡します。

2.  **`lib.rs`**: `create_rust_stream` が実行される

    - `create_rust_stream` は `RustNative` モジュールのメソッドで、`CompiledProgram` に include されています。
    - 引数が `String` であることを `string_arg` で確かめ、隠しインスタンス変数 `__lkt_rust__` から `RustHandle` を取り出します。
    - デコード済みの `CompiledProgram` と入力文字列を `fast_stream::create` に渡します。

3.  **`lib.rs`**: `lex` 関数が実行される

    - `fast_stream::create` は、まず `crate::lex` で全トークンを収集します。
    - `"hello"` は64 KiB未満なので、`RString::with_bytes` でStringのバイト列をその場で借りて、`vm::collect_tokens` を呼びます。
      64 KiB以上の入力なら、バイト列をコピーし、`nupur::gvl::without_gvl` でGVLを手放して呼びます（第8章参照）。

4.  **`vm.rs`**: `collect_tokens` 関数が実行される

    - `VmState` が初期化され、コンパイル済みプログラム (`prog`) と入力バイト列 (`bytes`) への参照が設定されます（第9章参照）。
    - `step()` 関数をループで繰り返し呼び出し、VMを実行します。

5.  **`opcodes.rs`**: 各オペコードが実行される

    - `step()` 関数から `opcodes::execute` が呼び出され、VMの現在の命令 (`opcode`) に応じた処理が行われます。
    - 例えば、以下のようなオペコードが実行されるでしょう。
        - `OP_MARK`: トークンの開始位置を記録します。
        - `OP_DFA_RUN`: DFA（決定性有限オートマトン）が入力バイト列に対してマッチングを行います。
        - `OP_EMIT`: トークンが識別されると、その情報 (`token_id`, `start`, `length`) が生成されます。
        - `OP_DFA_RUN_IF_MATCH`: DFA でマッチし、失敗したら引数の命令位置へジャンプします。
    - これらのオペコードは `VmState` を変更し、最終的に `VmResult::Emit` か `VmResult::Halt` を返します（第9章参照）。

6.  **`fast_stream.rs`**: トークンをバッファに格納し、`LexStream` を作る

    - `vm::collect_tokens` が返したトークンの `Vec` を `TokenBuffer::from_tokens` で `TokenBuffer` に変換します（第9章参照）。
    - `TokenBuffer` を入れた `StreamBox` と、スロットに入れる入力文字列から、`LexStream` のRubyオブジェクトを作ります。

7.  **Ruby側**: `stream.eof?` や `stream.advance` でアクセス

    - `program.stream` が返すのは、`LexStream` を包んだ `Runner` です。
    - Rubyのコードは `eof?` や `advance` といったメソッドを呼び出すことで、バッファリングされたトークンを一つずつ取得できるようになります。
    - Ruby側から見るとストリーミングされているように見えますが、実際にはRust側で一度に全トークンが生成され、バッファリングされています（第8章、第9章参照）。

`lowlevel_each` の場合は、手順2で `create_rust_stream` の代わりに `each_rust_native` が呼ばれます。
`each_rust_native` は全トークンを集め終えてから、1トークンずつブロックに `id, start, len` の3つの引数を渡します（Nupurの `yield_values`）。
`tokenize` の場合は `lex_rust_native` が呼ばれ、全トークンを `[id, start, len, id, start, len, ...]` という1本のArrayにして返します。
Ruby側の `while` ループが、それを3つずつ取り出して `Token` を作ります。

---

## 10.8 次のステップ

### さらに学ぶには

#### The Rust Programming Language
- https://doc.rust-lang.org/book/
- 公式チュートリアル、無料で完全版

#### Rust by Example
- https://doc.rust-lang.org/rust-by-example/
- 例題ベースで学べる

#### Nupur の README
- [vendor/nupur/README.ja.md](../../vendor/nupur/README.ja.md)
- LexerKitの拡張ライブラリが使っているRubyバインディング層の説明

### 試してみること

#### テストを実行
```bash
cargo test -p lexer_kit_core
```

#### コードを変更してみる
- オペコードに println! を追加して実行を追跡
- 新しいヘルパー関数を追加

#### ベンチマークを実行
```bash
bundle exec ruby benchmark/api_comparison.rb
```

---

## 10.9 この章のまとめ

✅ **読解順序**
- lib.rs → types.rs → vm.rs → opcodes.rs → fast_stream.rs
- エントリポイントから始めて、呼び出し順に読む

✅ **各ファイルの役割**
- lib.rs: モジュール構成（lexer_kit_core）とRuby連携の定義（ext/lexer_kit_rust）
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
