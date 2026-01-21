# 第9章: LexerKitに見る実践的なRustパターン

[← 第8章](./08-ffi.md) | [目次](./README.md) | [第10章 →](./10-next-steps.md)

---

これまでの章でRustの基本的な文法、所有権、エラー処理、モジュールシステムなどを学んできました。この章では、それらの知識を総動員し、実際のLexerKitのコードがどのように設計・実装されているかを見ていきます。

ここで紹介するパターンは、Rustで高性能かつ安全なアプリケーションを開発する上で非常に役立つものです。実際のコードを通して、各概念がどのように組み合わされているかを理解しましょう。

## この章で学ぶこと

- **VMループの実装**: 状態遷移を伴う効率的なメインループの書き方
- **状態構造体の設計**: 所有データと借用データを組み合わせた安全な構造体
- **バイト列処理の技法**: スライスとイテレータを用いた高速なデータ操作
- **オペコードディスパッチ**: `match` を使った効率的な命令実行
- **トークン収集**: Rubyへの橋渡しを考慮したデータ収集戦略

---

## 9.1 VMループパターン

LexerKitのVMは命令を順次実行してトークンを生成します。

### 基本構造

```rust
// vm.rsより
// `step` 関数はVMのステップ実行を担う
// `vm` を可変参照 (`&mut VmState`) で受け取ることで、VMの状態を更新できる
pub fn step(vm: &mut VmState) -> StepResult {
    let mut step_count = 0u32; // 無限ループ防止用のカウンタ

    // VMの命令ポインタ (`vm.ip`) が命令リストの範囲内である限りループ
    while (vm.ip as usize) < vm.prog.instructions.len() {
        // 現在の命令 (`instr`) を不変参照で取得
        // `instr.arg()` で命令の引数を取得（ゼロコスト抽象化の一例）
        let instr = &vm.prog.instructions[vm.ip as usize];
        let opcode = instr.opcode;
        let arg = instr.arg();

        // 字句解析における無限ループ（状態が変化しない）を防止するための安全策
        step_count += 1;
        if step_count > MAX_STEPS_PER_TOKEN {
            // MAX_STEPS_PER_TOKEN を超えたら強制終了
            // LexerKitではエラーではなくHaltとして扱う
            return StepResult::Halt;
        }

        // OP_HALTオペコードを見つけたらVMを停止
        if opcode == OP_HALT {
            return StepResult::Halt;
        }

        // `opcodes::execute` 関数を呼び出してオペコードを実行
        // 戻り値はタプルで、`VmResult` と `Option<EmitResult>`
        let (result, emit) = opcodes::execute(vm, opcode, arg);

        // `match` 式でオペコード実行結果を網羅的に処理
        match result {
            VmResult::Emit => {
                // `Emit` 結果の場合、`if let` で`emit` が `Some` かどうかを確認
                if let Some(emit_result) = emit {
                    return StepResult::Emit(emit_result); // トークン発行して早期リターン
                }
            }
            VmResult::Halt => return StepResult::Halt, // VM停止して早期リターン
            VmResult::Continue => {}  // ループを継続
        }
    }

    // 命令リストの終端に達したらVMを停止
    StepResult::Halt
}
```

### ポイント

1.  **`&mut VmState` による状態管理**:
    - `step` 関数は `vm` を**可変参照** (`&mut VmState`) として受け取ります。これにより、`vm.pos`, `vm.ip` といったVMの内部状態を安全かつ効率的に変更できます。所有権をムーブしないため、`VmState` は呼び出し元で引き続き利用可能です。
2.  **`while` ループと早期リターン**:
    - 命令実行のメインロジックは `while` ループで構成されています。特定の条件（`OP_HALT` の発見、トークンの発行 `VmResult::Emit`、無限ループ防止カウンタ超過）が満たされると、`return` によって関数から**早期リターン**し、ループを抜けます。
3.  **`match` 式による結果の網羅的処理**:
    - `opcodes::execute` から返される `VmResult` を `match` 式で処理しています。これにより、`Emit`, `Halt`, `Continue` のすべてのケースをコンパイラに強制され、エラー処理のし忘れを防ぎます（第5章参照）。
4.  **安全な終了条件**:
    - `step_count` 変数を用いた無限ループ防止のカウンタは、LexerKitのようなパーサーにおける重要な安全策です。これにより、意図しない状態遷移によるプログラムのフリーズを防ぎます。

---

## 9.2 状態構造体パターン: `VmState` の設計

`VmState` は、字句解析器の現在の状態を保持する非常に重要な構造体です。この構造体は、**所有権と借用**の概念が組み合わされて設計されている良い例です。

```rust
// types.rsより
// `VmState` はライフタイムパラメータ `'a` を持つ
pub struct VmState<'a> {
    // ------ 不変データへの参照（借用） ------
    // `CompiledProgram` と入力バイト列 (`&[u8]`) は、
    // `VmState` 自身が所有するのではなく、外部から借用している
    pub prog: &'a CompiledProgram, // コンパイルされた字句解析プログラム
    pub bytes: &'a [u8],           // 解析対象の入力バイト列

    // ------ 可変な状態（VmStateが所有） ------
    // これらは `VmState` 自身が所有し、内部で値を変更できる
    pub pos: usize,              // 現在の入力位置
    pub mark: usize,             // 現在のトークンの開始位置
    pub ip: u32,                 // 命令ポインタ (次に実行する命令のインデックス)
    pub failed: bool,            // 直前のマッチが失敗したかどうかのフラグ
    pub last_match_len: usize,   // 最後にマッチした長さ
    pub last_match_order: u16,   // 最後にマッチしたパターンの優先順位
    pub last_match_ip: u32,      // 最後にマッチしたときの命令ポインタ
    pub best_match_len: usize,   // 最良マッチの長さ（最長一致判定用）
    pub best_match_order: u16,   // 最良マッチの優先順位
    pub best_match_ip: u32,      // 最良マッチの命令ポインタ
    pub mode: u16,               // 現在のモード
    pub mode_stack: [u16; MAX_MODE_STACK], // モードスタック（固定サイズ配列）
    pub mode_sp: u8,             // モードスタックのスタックポインタ
    pub pending_token_id: u16,   // 保留中のトークンID
    pub has_pending_token: bool, // 保留中のトークンがあるか
    pub last_emit_pos: usize,    // 最後にトークンを発行した位置
    pub zero_progress_count: u16, // ゼロ進行回数（無限ループ検出用）
    pub error: Option<&'static str>, // 発生したエラーメッセージ（あれば）
}
```

### ライフタイム `'a'` の意味

`pub struct VmState<'a> { pub prog: &'a CompiledProgram, pub bytes: &'a [u8], /* ... */ }`

ここでの `'a` は**ライフタイムパラメータ**です（第3章参照）。これはコンパイラに対して以下の制約を伝えています。

> **「`VmState` インスタンスが存在する間、その中に含まれる `prog` と `bytes` への参照も常に有効でなければならない」**

もし `VmState` が借用している `prog` や `bytes` が `VmState` 自身よりも先に解放されてしまうと、`VmState` は無効な参照（ダングリングポインタ）を持つことになります。`'a` というライフタイム注釈があることで、Rustコンパイラはこの安全性をコンパイル時に厳密にチェックしてくれます。

### コンストラクタパターン `new`

`VmState` のインスタンスを初期化するための `new` 関数は、以下のように定義されます。

```rust
impl<'a> VmState<'a> {
    // `prog` と `bytes` は借用として受け取る
    pub fn new(prog: &'a CompiledProgram, bytes: &'a [u8]) -> Self {
        // default_mode_offset が命令リストの範囲内か境界チェック
        let ip = if (prog.default_mode_offset as usize) < prog.instructions.len() {
            prog.default_mode_offset
        } else {
            0  // 範囲外なら0にフォールバック
        };

        Self {
            // フィールド初期化のショートハンド (引数名とフィールド名が同じ場合)
            prog,  // prog: prog と同じ意味
            bytes, // bytes: bytes と同じ意味
            pos: 0,
            mark: 0,
            ip,
            failed: false,
            last_match_len: 0,
            last_match_order: 0xFFFF,  // 無効値で初期化
            last_match_ip: 0,
            best_match_len: 0,
            best_match_order: 0xFFFF,
            best_match_ip: 0,
            mode: 0,
            mode_stack: [0; MAX_MODE_STACK],  // 固定サイズ配列をゼロで初期化
            mode_sp: 0,
            pending_token_id: 0,
            has_pending_token: false,
            last_emit_pos: 0,
            zero_progress_count: 0,
            error: None,
        }
    }
}
```

---

## 9.3 バイト列処理パターン

LexerKitでは、入力テキストを `&[u8]` (バイトスライス) として扱い、高速かつ効率的に処理します。

### `VmState` におけるスライス操作

`VmState` には、現在の入力位置 (`pos`) を利用してバイト列を効率的に操作するヘルパーメソッドが用意されています。これらはすべてコピーなしで動作します。

```rust
impl<'a> VmState<'a> {
    // 現在位置 (`self.pos`) 以降の入力バイト列スライスを返す
    // コピーは発生せず、元のバイト列への参照 (`&'a [u8]`) を返す
    #[inline] // 小さな関数なのでインライン化を推奨
    pub fn remaining_bytes(&self) -> &'a [u8] {
        &self.bytes[self.pos..]
    }

    // 現在位置のバイトを返す。入力の終端 (`EOF`) なら `None` を返す
    // `Option<u8>` を返すことで、安全にアクセスできる（第5章参照）
    #[inline]
    pub fn current_byte(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied() // `get()` は `Option<&u8>`、`copied()` で `Option<u8>` へ変換
    }

    // 入力終端 (`EOF`) かどうかをチェック
    #[inline]
    pub fn is_eof(&self) -> bool {
        self.pos >= self.bytes.len()
    }
}
```

### DFA実行におけるバイト処理

DFA (決定性有限オートマトン) による字句解析の核となる部分です。入力バイト列をイテレートし、状態を遷移させながらパターンをマッチさせます。

```rust
// dfa.rsより
// DfaMatch はマッチした長さのみを保持（トークンIDはVM側で管理）
pub struct DfaMatch {
    pub length: usize,
}

pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
    let mut state = 1u16;  // 開始状態 (DFAの状態は通常1から始まる、0はデッド状態)
    let mut last_accept: Option<DfaMatch> = None; // 最長マッチを記録

    // 開始状態が受理状態（マッチ完了状態）かチェック（ゼロ長マッチ用）
    if self.accept_tokens[state as usize] != 0xFFFF {
        last_accept = Some(DfaMatch { length: 0 });
    }

    // バイト列をインデックス付きでイテレート
    // `enumerate()` で `(インデックス, &バイト値)` のペアを取得
    for (i, &byte) in bytes.iter().enumerate() {
        // バイト値から文字クラス (`cls`) を決定
        // `byte as usize` は `u8` から `usize` への安全な変換
        let cls = self.byte_class[byte as usize];

        // 現在の状態 (`state`) と文字クラス (`cls`) に基づいて、
        // 遷移テーブル (`transitions`) から次の状態を検索
        let idx = (state as usize) * (self.class_count as usize)
                + (cls as usize);
        state = self.transitions[idx];

        // デッド状態（これ以上マッチが進まない状態）ならループを終了
        if state == 0 {
            break;
        }

        // 現在の状態が受理状態なら、その時点でのマッチ長を記録
        if self.accept_tokens[state as usize] != 0xFFFF {
            last_accept = Some(DfaMatch { length: i + 1 }); // i+1 はマッチした文字の長さ
        }
    }

    last_accept // 最長マッチが見つかっていれば返す
}
```

### ポイント

1.  **`for (i, &byte)` でのイテレーション**:
    - `bytes.iter().enumerate()` は `(usize, &u8)` のイテレータを返します。
    - `&byte` でパターンマッチすることで、`u8` の値そのもの (`byte`) を取り出すことができます。これは `*byte` と書くのと同等ですが、`for` ループのパターン内でより簡潔に書くRustらしい方法です（第4章参照）。
2.  **`byte as usize` による安全な配列アクセス**:
    - `byte` は `u8` 型なので、その値は `0` から `255` の範囲に収まることが保証されています。
    - `byte_class` 配列のサイズが `256` （`0` から `255` までのインデックス）であるため、`byte as usize` は常に有効なインデックスとなり、**境界チェックは不要とコンパイラが判断**できます。これにより、高速なアクセスが可能です（第7章参照）。
3.  **`Option` による最長マッチの管理**:
    - `last_accept: Option<DfaMatch>` を使うことで、DFAが入力の途中で受理状態を通過した場合にその情報を保持しつつ、最終的な最長マッチを効率的に選択しています。`None` で初期化することで、マッチしないケースも安全に表現できます（第5章参照）。
    - **注意**: `DfaMatch` はマッチした長さのみを返し、トークンIDは含みません。トークンIDはVM側で別途管理されます。
4.  **コピーなしのバイトスライス**:
    - `run` 関数は `bytes: &[u8]` を引数に取ります。これは入力バイト列への参照であり、関数呼び出し時に**データのコピーは一切発生しません**。これにより、LexerKitの性能が向上します（第4章参照）。

---

## 9.4 オペコードディスパッチ

字句解析VMの核となるのが、各オペコード（命令）の実行ロジックです。ここでは、`VmState` を変更しながら、命令に応じた処理を行い、VMの実行結果を返します。

### 実行関数 `opcodes::execute`

```rust
// opcodes.rsより
// 各オペコードの実行ロジックを担う関数
// `vm` の状態を変更し、実行結果をタプルで返す
pub fn execute(vm: &mut VmState, opcode: u8, arg: u32) -> (VmResult, Option<EmitResult>) {
    // `match` 式で `opcode` の値に応じて処理を分岐
    // Rustの `match` は網羅的であるため、すべてのオペコードを処理する必要がある
    match opcode {
        OP_MARK => {
            vm.mark = vm.pos; // トークンの開始位置をマーク
            vm.ip += 1;       // 命令ポインタを1進める
            (VmResult::Continue, None) // 処理を継続し、トークンは発行しない
        }
        OP_DFA_RUN => {
            let dfa_idx = arg as usize;
            // DFAインデックスが範囲外の場合はマッチ失敗として扱い、処理を継続
            if dfa_idx >= vm.prog.dfa_tables.len() {
                vm.failed = true;
                vm.last_match_len = 0;
                vm.ip += 1;
                return (VmResult::Continue, None);
            }

            let dfa = &vm.prog.dfa_tables[dfa_idx]; // 該当DFAテーブルを取得
            let bytes = vm.remaining_bytes();      // 残りの入力バイト列を取得

            // DFAを実行し、マッチ結果があれば`m`に格納
            // 注意: DfaMatch は length のみを含み、token_id は含まない
            if let Some(m) = dfa.run(bytes) {
                vm.pos += m.length;           // 入力位置をマッチした長さだけ進める
                vm.last_match_len = m.length; // 最後にマッチした長さを記録
                vm.failed = false;            // マッチ成功フラグ
            } else {
                vm.failed = true;             // マッチ失敗フラグ
                vm.last_match_len = 0;
            }
            vm.ip += 1;
            (VmResult::Continue, None)
        }
        OP_EMIT => {
            // pending_token_idがあればそれを優先（キーワード検索等で設定される）
            let token_id = if vm.has_pending_token {
                let id = vm.pending_token_id;
                vm.has_pending_token = false;
                id
            } else {
                arg as u16  // なければ引数のトークンIDを使用
            };

            let start = vm.mark;               // トークンの開始位置
            let length = vm.pos - vm.mark;     // トークンの長さ
            vm.mark = vm.pos;                  // マークを現在位置に更新

            vm.ip += 1;
            // `VmResult::Emit` と、発行するトークンの詳細 (`EmitResult`) を返す
            (VmResult::Emit, Some(EmitResult { token_id, start, length }))
        }
        OP_JUMP => {
            vm.ip = arg; // 命令ポインタを `arg` で指定されたアドレスに設定
            (VmResult::Continue, None)
        }
        OP_JUMP_IF_FAIL => {
            if vm.failed {
                vm.ip = arg; // マッチ失敗していればジャンプ
            } else {
                vm.ip += 1; // 成功していれば次の命令へ
            }
            (VmResult::Continue, None)
        }
        // ... 他のオペコード
        // どのオペコードにもマッチしない場合
        _ => {
            vm.error = Some("Unknown opcode"); // エラーメッセージを設定
            (VmResult::Halt, None)             // VM停止
        }
    }
}
```

### ポイント

1.  **`match` 式による網羅的なディスパッチ**:
    - `opcode` の値に基づいて処理を分岐するために、Rustの強力な `match` 式を使用しています。`match` はすべての可能性を網羅することをコンパイラに強制するため、**オペコードの処理漏れを防ぎ、安全性を高めます**（第5章参照）。
2.  **VM状態 (`&mut VmState`) の変更**:
    - `execute` 関数は `vm` を可変参照で受け取り、`vm.pos`, `vm.ip`, `vm.mark`, `vm.failed` など、VMの内部状態をオペコードの処理に応じて適切に更新します。
3.  **タプルによる複数結果の返却**:
    - この関数は `(VmResult, Option<EmitResult>)` というタプルを戻り値としています。これにより、**VMの継続・停止・トークン発行**というメインの実行結果 (`VmResult`) と、**発行されたトークンの詳細** (`Option<EmitResult>`) という複数の情報を一つの戻り値で明確に表現しています。
4.  **`_` によるデフォルトケースの処理**:
    - `match` 式の `_` パターンは、他のどのパターンにもマッチしない場合のデフォルトケースを表します。ここでは、未知のオペコードが来た場合にエラーとしてVMを停止させる安全策として機能しています。

---

## 9.5 トークン収集パターン

字句解析器の最終的な目的は、入力からトークンのシーケンスを生成することです。Rustでこれを実現する方法にはいくつかありますが、LexerKitでは主に2つのパターンが考えられます。それぞれにメリットとデメリット、そして使いどころがあります。

### パターン1: `Vec` による一括収集（バッチ処理）

`collect_tokens` 関数は、VMが生成するすべてのトークンを `Vec` に収集し、最終的にその `Vec` を返します。

```rust
// vm.rsより
// 全てのトークンを一括で収集する関数
// 主にRubyへ結果を返す際に、FFI呼び出し回数を最小化するために利用される
pub fn collect_tokens(
    prog: &CompiledProgram, // コンパイル済みプログラム (不変参照)
    bytes: &[u8],           // 入力バイト列 (不変参照)
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    let mut vm = VmState::new(prog, bytes); // 新しいVM状態を初期化
    let mut tokens = Vec::new();            // 収集したトークンを格納するVec

    loop { // VMがHaltするまでループ
        match step(&mut vm) { // VMを1ステップ実行
            StepResult::Emit(emit) => {
                // トークンフィルタリング: 長さが0でない、かつ有効なIDのトークンのみ収集
                if emit.length > 0 && is_valid_token_id(emit.token_id) {
                    tokens.push((emit.token_id, emit.start, emit.length));
                }
            }
            StepResult::Halt => {
                // VMが停止した場合、エラーがあればそれを返す
                if let Some(err) = vm.error {
                    return Err(err);
                }
                break; // エラーがなければループを抜ける
            }
        }
    }

    Ok(tokens) // 収集したトークンのVecを返す
}
```

### パターン2: `Iterator` によるオンデマンド生成

`TokenIterator` は、`Iterator` トレイトを実装することで、要求された時に1つずつトークンを生成します。

```rust
pub struct TokenIterator<'a> {
    vm: VmState<'a>, // 内部にVMの状態を持つ
    done: bool,      // イテレーションが完了したかを示すフラグ
}

impl<'a> Iterator for TokenIterator<'a> {
    type Item = (u16, usize, usize); // 返す要素の型を定義

    fn next(&mut self) -> Option<Self::Item> {
        if self.done {
            return None; // イテレーションが既に完了していたらNoneを返す
        }

        loop { // 次のトークンが見つかるか、VMが停止するまでループ
            match step(&mut self.vm) {
                StepResult::Emit(emit) => {
                    // フィルタリング: 長さが0でない、かつ有効なIDのトークンのみを返す
                    if emit.length > 0 && is_valid_token_id(emit.token_id) {
                        return Some((emit.token_id, emit.start, emit.length));
                    }
                    // フィルタリングで除外されたトークンはスキップし、次のステップへ
                }
                StepResult::Halt => {
                    // VMが停止したら、イテレーションも終了
                    self.done = true;
                    return None;
                }
            }
        }
    }
}
```

### トレードオフ: `Vec` vs `Iterator`

| 特徴 | `Vec` による一括収集 | `Iterator` によるオンデマンド生成 |
|---|---|---|
| **メモリ効率** | 全てのトークンをメモリに保持するため、入力サイズが大きいと多くのメモリを消費する。 | トークンを1つずつ生成し、直前のトークンを保持するだけなので、メモリ消費が少ない。 |
| **FFIとの相性** | RubyへのFFI呼び出しは1回で済むため、Rubyから呼ぶ場合は効率が良い。 | `next()` を呼ぶたびにFFI呼び出しが必要になるため、Rubyから呼ぶ場合はオーバーヘッドが大きい。 |
| **レイテンシ** | 全てのトークンが生成されるまで結果が返らない。 | 最初のトークンはすぐに生成される。 |
| **複雑性** | 実装は比較的単純。 | `Iterator` トレイトの実装が必要で、やや複雑。 |
| **エラー処理** | `Result` で一括してエラーを返せる。 | `next()` メソッドは `Option` を返すため、エラー処理が難しい。エラーを扱う場合は、`Item` を `Result<Token, Error>` のようにする必要がある。 |

LexerKitでは、Ruby側へのFFI呼び出しのオーバーヘッドを考慮し、通常 `collect_tokens` のように一括で `Vec` を返すアプローチが取られています。

---

## 9.6 この章のまとめ

✅ **VMループ**
- `while` + 早期 `return` でループ制御
- `match` で結果を網羅的に処理
- 無限ループ防止の安全策

✅ **状態構造体**
- ライフタイム `'a` で参照の有効期間を保証
- 不変データ（prog, bytes）と可変状態（pos, ip）を分離
- コンストラクタで初期化

✅ **バイト列処理**
- `&[u8]` スライスでコピーなし処理
- `.iter().enumerate()` でインデックス付きループ
- `byte as usize` で安全な配列アクセス

✅ **オペコードディスパッチ**
- 大きな `match` 式で全パターンを網羅
- タプルで複数の結果を返す
- `_` でデフォルトケースを処理

---

## 確認問題

1. `VmState<'a>` の `'a` は何を表していますか？

2. 次のコードで `&byte` を使う理由は何ですか？
   ```rust
   for (i, &byte) in bytes.iter().enumerate() {
   ```

3. `collect_tokens` がトークンを `Vec` に収集する理由は何ですか？イテレータを直接返さない理由は？

<details>
<summary>回答を見る</summary>

1. **ライフタイムパラメータ**です。VmState が有効な間、`prog` と `bytes` への参照も有効でなければならないという制約を表します。VmState は参照を保持するので、参照元が先に破棄されないことを保証します。

2. **参照を外して値を取得するため**です。`bytes.iter()` は `&u8` のイテレータを返しますが、`&byte` とパターンマッチすることで `u8` 値を直接取得できます。これは `*byte` と同等です。

3.
   - **Ruby境界をまたぐ回数を最小化**するため。イテレータだと `next()` ごとにRuby-Rust間の呼び出しが発生
   - **エラー処理を一箇所で行う**ため。バッチ処理ならエラーを `Result` で返せる
   - **パフォーマンス**。Rust内で完結することで最速

</details>

---

[← 第8章](./08-ffi.md) | [目次](./README.md) | [第10章: 実践：コードを読んでみよう →](./10-next-steps.md)
