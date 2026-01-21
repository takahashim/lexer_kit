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

1.  **`lib.rs` (約50行)**:
    - **目的**: クレートのエントリポイントであり、LexerKitの公開APIとモジュール構成全体を定義しています。
    - **読むべき理由**: ここを読むことで、クレートがどのモジュールで構成されているか、そしてRubyに対してどのような機能を提供しているかの全体像を把握できます（第6章、第8章参照）。
2.  **`types.rs` (約320行)**:
    - **目的**: VMの状態 (`VmState`) や、コンパイルされた字句解析プログラムの構造 (`CompiledProgram`, `Instruction`) など、プロジェクト全体で使われる主要なデータ構造を定義しています。
    - **読むべき理由**: ロジックを理解する前に、そのロジックが操作するデータ構造を把握しておくことが重要です（第9章参照）。
3.  **`vm.rs` (約270行)**:
    - **目的**: 字句解析VMの実行エンジンです。命令を解釈し、トークンを生成する主要なロジックが含まれています。
    - **読むべき理由**: `step()` や `collect_tokens()` の実装を通して、VMのメインループやトークン収集のフロー、および状態管理がどのように行われているかを理解できます（第9章参照）。
4.  **`opcodes.rs` (約750行、主要部分のみ)**:
    - **目的**: 各オペコード（VM命令）が具体的な処理としてどのように実装されているかを定義しています。
    - **読むべき理由**: `match` 式によるオペコードのディスパッチと、それぞれの命令がVMの状態にどのような影響を与えるかを詳細に学ぶことができます（第9章参照）。
5.  **`fast_stream.rs` (約480行)**:
    - **目的**: LexerKitがRubyに対して提供する、高速なストリーミングインターフェース (`LexStream`) の実装です。`rb-sys` を直接使った低レベルなFFI連携が含まれます。
    - **読むべき理由**: LexerKitの性能の鍵となる部分であり、`rb-sys` とRubyのGCとの注意深い連携方法を学ぶ実践的な例となります（第8章参照）。

---

## 10.2 `lib.rs` を読んでクレートの全体像を把握する



### ファイルの目的

`lib.rs` はライブラリクレートの**エントリポイント**です。LexerKitが提供する公開APIを定義し、クレート内のモジュールツリーを構築します。つまり、Ruby側から見たLexerKitの「顔」となるファイルです。



### 読むべきポイント



1.  **モジュール宣言 (`mod ...;`)**:

    ```rust

    // クレートに含まれる全てのサブモジュールをここで宣言している

    mod deserializer; // RubyのデータをRustの型に変換

    mod dfa;          // DFAロジック

    mod fast_stream;  // LexStreamの実装

    mod opcodes;      // オペコードの実装

    mod trie;         // Trie検索ロジック

    mod types;        // データ構造の定義

    mod vm;           // VMの実行エンジン

    ```

    → ここで `mod` キーワードが使われている各ファイルが、クレートの論理的なモジュールツリーの枝葉になっていることが分かります（第6章参照）。



2.  **`RustHandle` クラスの定義**:

    ```rust

    // #[magnus::wrap] マクロでRustのstructをRubyクラスとして公開

    #[magnus::wrap(class = "LexerKit::IR::RustHandle", free_immediately, size)]

    struct RustHandle {

        prog: RefCell<CompiledProgram>, // コンパイル済みプログラムを保持

    }

    ```

    → `magnus` クレートの `#[wrap]` マクロを使って、Rustの構造体をRubyから直接扱えるようにしています（第8章参照）。`RefCell` を使っているのは、`CompiledProgram` の内容を内部で可変にしたいが、`RustHandle` 自体は不変参照でアクセスされる可能性があるためです。



3.  **`#[magnus::init]` 関数**:

    ```rust

    // `magnus` の初期化関数。Rubyのgemが読み込まれると自動的に実行される

    #[magnus::init]

    fn init(ruby: &Ruby) -> Result<(), Error> {

        // Rubyのモジュール (`LexerKit`, `LexerKit::IR`) を定義

        let lexer_kit = ruby.define_module("LexerKit")?;

        let ir = lexer_kit.define_module("IR")?;



        // Rubyのクラス (`LexerKit::IR::RustHandle`) とそのメソッドを定義

        let rust_handle = ir.define_class("RustHandle", ruby.class_object())?;

        rust_handle.define_method("lex_native", method!(RustHandle::lex_native, 1))?;

        // 他にも、LexStreamなどのクラスやメソッドがここでRubyに公開される

        Ok(())

    }

    ```

    → ここがRubyとRustの連携の起点です。Ruby側で `require 'lexer_kit'` した際に、`magnus` がこの `init` 関数を呼び出し、Rustで定義された機能がRubyのクラスやメソッドとして利用可能になります（第8章参照）。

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



1.  **`step()`: VMの1ステップ実行**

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



2.  **`collect_tokens()`: 全トークンの一括収集**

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

        let dfa = &vm.prog.dfa_tables[arg as usize]; // 引数からDFAテーブルを取得

        let bytes = vm.remaining_bytes();            // 残りの入力バイト列を取得



        // DFAを実行し、マッチ結果があれば処理

        // 注意: DfaMatch は length のみを含み、token_id は含まない

        if let Some(m) = dfa.run(bytes) {

            vm.pos += m.length;           // 入力位置をマッチした長さだけ進める

            vm.last_match_len = m.length; // マッチした長さをVMに記録

            vm.failed = false;            // マッチ成功フラグをセット

        } else {

            vm.failed = true;             // マッチ失敗フラグをセット

        }

        vm.ip += 1;

        (VmResult::Continue, None)

    }

    ```

    → 字句解析の最も重要な処理の一つで、`dfa.run()` が第9章で解説したバイト列処理パターンを用いてDFAを実行します。結果に応じて `vm.pos` や `vm.failed` といったVMの状態が更新されます。トークンIDはDFAの結果には含まれず、`OP_EMIT` オペコードの引数として別途指定されます。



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



4.  **`OP_JUMP_IF_FAIL`**: 条件分岐（失敗時ジャンプ）

    ```rust

    OP_JUMP_IF_FAIL => {

        if vm.failed { // 直前のオペコードがマッチに失敗していれば

            vm.ip = arg;  // `arg` で指定された命令アドレスへジャンプ

        } else {

            vm.ip += 1;   // 成功していれば次の命令へ進む

        }

        (VmResult::Continue, None)

    }

    ```

    → 字句解析のロジックにおいて、パターンマッチの成功/失敗に応じて次に実行する命令を変更するために使われる、基本的な制御フローオペコードです。

---

## 10.6 `fast_stream.rs` を読んで高速ストリーミングの秘訣を探る



### ファイルの目的

`fast_stream.rs` は、LexerKitがRubyに対して提供する **`LexerKit::LexStream` クラスの実装**です。このファイルは、字句解析結果をRuby側へ効率的にストリーム配信するための高速なインターフェースを提供します。特に、`rb-sys` を直接使った低レベルなFFI連携の実践例として重要です。



### 注目すべきポイント



1.  **`rb-sys` による低レベル実装**:

    LexerKitのパフォーマンスクリティカルな部分であるため、`magnus` の高レベルな抽象化を避け、`rb-sys` を直接利用してRubyのC APIを呼び出しています。

    ```rust

    // クラス定義とメソッドのRubyへの公開

    pub fn init_lex_stream() {

        unsafe { // `rb-sys` のAPIは安全性がRustコンパイラによって検証できないため、`unsafe` ブロックが必要（第8章参照）

            // Rubyのモジュール (`LexerKit`) を取得し、その下に `LexStream` クラスを定義

            let class = rb_sys::rb_define_class_under(

                rb_sys::rb_const_get(rb_sys::rb_cObject,

                    rb_sys::rb_intern(c"LexerKit".as_ptr())),

                c"LexStream".as_ptr(), // クラス名

                rb_sys::rb_cObject,    // 親クラス (ここでは `Object`)

            );



            // `eof?` や `advance` といったRubyのインスタンスメソッドを定義

            // それぞれ `lex_stream_eof` や `lex_stream_advance` といったRust関数に対応

            rb_sys::rb_define_method(class, c"eof?".as_ptr(),

                lex_stream_eof as _, 0);

            rb_sys::rb_define_method(class, c"advance".as_ptr(),

                lex_stream_advance as _, 0);

            // 他のメソッドも同様に定義される

        }

    }

    ```

    → ここでは、Rubyの `Object` クラスの下に `LexerKit::LexStream` というクラスを定義し、Rustで実装された関数をRubyのメソッドとして公開しています。`unsafe` が多用されていることに注目してください。



2.  **トークンバッファの構造**:

    `LexStream` と `FastTokenBuffer` 構造体は、字句解析されたトークンをRust側で効率的に管理するために使われます。

    ```rust

    // LexStream はミニマルな構造で、FastTokenBuffer をラップしている

    pub struct LexStream {

        buffer: FastTokenBuffer,

    }



    // FastTokenBuffer はフラット配列でトークンデータを管理

    pub(crate) struct FastTokenBuffer {

        data: Vec<i32>,  // [token_id, start, len] × count の平坦な配列

        count: usize,    // トークンの総数

        index: usize,    // 現在の読み出し位置

    }

    ```

    → 字句解析で得られたトークンは、Rubyに一つずつ渡すのではなく、一度この `FastTokenBuffer` に格納されます。トークンデータは `[token_id, start, len]` の3要素を1トークンとする平坦な配列として保持され、メモリアクセスの局所性を高めています。これにより、RubyとRustの間で頻繁にコンテキストスイッチが発生するのを防ぎ、パフォーマンスを最適化しています（第8章参照）。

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

    → RubyからRustの機能が呼び出されます（FFIの開始）。



2.  **`lib.rs`**: `create_rust_stream` 関数が呼ばれる

    - `lib.rs` の `RustHandle` に定義されたRubyのメソッドが呼び出されます。

    - ここで `fast_stream.rs` の初期化処理へ処理が渡されます。



3.  **`fast_stream.rs`**: `lex_stream_init` 関数が実行される

    - この関数は `rb-sys` を使って実装されており、Rubyから渡された入力文字列をRust側で処理可能な形式に変換します。

    - **入力文字列をRubyのインスタンス変数に保存**し、GCから保護します（第8章参照）。

    - その後、`collect_tokens_to_buffer` (これは内部的に `vm.rs` の `collect_tokens` を呼び出す) を使って、入力文字列から**すべてのトークンを一括で収集**します（第9章参照）。



4.  **`vm.rs`**: `collect_tokens` 関数が実行される

    - `VmState` が初期化され、コンパイル済みプログラム (`prog`) と入力バイト列 (`bytes`) への参照が設定されます（第9章参照）。

    - `step()` 関数をループで繰り返し呼び出し、VMを実行します。



5.  **`opcodes.rs`**: 各オペコードが実行される

    - `step()` 関数から `opcodes::execute` が呼び出され、VMの現在の命令 (`opcode`) に応じた処理が行われます。

    - 例えば、以下のようなオペコードが実行されるでしょう。

        - `OP_MARK`: トークンの開始位置を記録します。

        - `OP_DFA_RUN`: DFA（決定性有限オートマトン）が入力バイト列に対してマッチングを行います。

        - `OP_EMIT`: トークンが識別されると、その情報 (`token_id`, `start`, `length`) が生成されます。

        - `OP_JUMP_IF_FAIL`: マッチの成否に応じてVMの命令ポインタがジャンプします。

    - これらのオペコードは `VmState` を変更し、最終的に `VmResult::Emit` か `VmResult::Halt` を返します（第9章参照）。



6.  **`fast_stream.rs`**: トークンをバッファに格納

    - `vm.rs` から `collect_tokens` が全トークンを収集し終えると、その結果は `LexStreamData` 内部の `FastTokenBuffer` に格納されます（第9章参照）。



7.  **Ruby側**: `stream.eof?` や `stream.advance` でアクセス

    - Rubyのコードは `stream` オブジェクトに対して `eof?` や `advance` といったメソッドを呼び出すことで、バッファリングされたトークンを一つずつ取得できるようになります。

    - この際、Ruby側から見るとまるでストリーミングされているかのように見えますが、実際にはRust側で一度に全トークンが生成され、バッファリングされているため、**Ruby-Rust間のFFI呼び出しは最小限**に抑えられています（第8章、第9章参照）。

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
