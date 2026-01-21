# 第9章: LexerKitのコードパターン

[← 第8章](./08-ffi.md) | [目次](./README.md) | [第10章 →](./10-next-steps.md)

---

## この章で学ぶこと

- VMループの実装パターン
- 状態構造体の設計
- バイト列処理の技法
- 実際のコードを読む練習

---

## 9.1 VMループパターン

LexerKitのVMは命令を順次実行してトークンを生成します。

### 基本構造

```rust
// vm.rsより
pub fn step(vm: &mut VmState) -> StepResult {
    let mut step_count = 0u32;

    // メインループ
    while (vm.ip as usize) < vm.prog.instructions.len() {
        let instr = &vm.prog.instructions[vm.ip as usize];
        let opcode = instr.opcode;
        let arg = instr.arg();

        // 無限ループ防止
        step_count += 1;
        if step_count > MAX_STEPS_PER_TOKEN {
            return StepResult::Halt;
        }

        // HALT命令
        if opcode == OP_HALT {
            return StepResult::Halt;
        }

        // オペコードを実行
        let (result, emit) = opcodes::execute(vm, opcode, arg);

        // 結果を処理
        match result {
            VmResult::Emit => {
                if let Some(emit_result) = emit {
                    return StepResult::Emit(emit_result);
                }
            }
            VmResult::Halt => return StepResult::Halt,
            VmResult::Continue => {}  // ループ継続
        }
    }

    StepResult::Halt
}
```

### ポイント

1. **可変借用**: `&mut VmState` で状態を変更
2. **早期リターン**: 条件に応じて即座に関数を抜ける
3. **match式**: 結果を網羅的に処理
4. **安全な終了**: 無限ループ防止のカウンタ

---

## 9.2 状態構造体パターン

### VmState の設計

```rust
// types.rsより
pub struct VmState<'a> {
    // 不変データへの参照
    pub prog: &'a CompiledProgram,
    pub bytes: &'a [u8],

    // 可変な状態
    pub pos: usize,           // 入力位置
    pub mark: usize,          // トークン開始位置
    pub ip: u32,              // 命令ポインタ
    pub failed: bool,         // マッチ失敗フラグ
    pub last_match_len: usize,
    pub last_token_id: u16,
    pub mode_stack: Vec<u32>,
    pub current_mode_offset: u32,
    pub error: Option<&'static str>,
}
```

### ライフタイムの意味

```rust
pub struct VmState<'a> {
    pub prog: &'a CompiledProgram,  // 'a: VmStateの生存期間
    pub bytes: &'a [u8],
}
```

これは「VmStateが存在する間、`prog`と`bytes`も有効でなければならない」という制約を表します。

### コンストラクタパターン

```rust
impl<'a> VmState<'a> {
    pub fn new(prog: &'a CompiledProgram, bytes: &'a [u8]) -> Self {
        Self {
            prog,
            bytes,
            pos: 0,
            mark: 0,
            ip: prog.default_mode_offset,
            failed: false,
            last_match_len: 0,
            last_token_id: 0,
            mode_stack: Vec::new(),
            current_mode_offset: prog.default_mode_offset,
            error: None,
        }
    }
}
```

---

## 9.3 バイト列処理パターン

### スライス操作

```rust
impl<'a> VmState<'a> {
    // 現在位置以降のバイト列
    #[inline]
    pub fn remaining_bytes(&self) -> &'a [u8] {
        &self.bytes[self.pos..]
    }

    // 現在のバイト（EOFならNone）
    #[inline]
    pub fn current_byte(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    // EOFチェック
    #[inline]
    pub fn is_eof(&self) -> bool {
        self.pos >= self.bytes.len()
    }
}
```

### DFA実行でのバイト処理

```rust
// dfa.rsより
pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
    let mut state = 1u16;  // 開始状態
    let mut last_match: Option<(usize, u16)> = None;

    // 開始状態が受理状態かチェック
    let initial_token = self.accept_tokens[1];
    if initial_token != 0xFFFF {
        last_match = Some((0, initial_token));
    }

    // バイト列をイテレート
    for (i, &byte) in bytes.iter().enumerate() {
        // バイト→クラス変換
        let cls = self.byte_class[byte as usize];

        // 遷移テーブル参照
        let idx = (state as usize) * (self.class_count as usize)
                + (cls as usize);
        state = self.transitions[idx];

        // デッド状態なら終了
        if state == 0 {
            break;
        }

        // 受理状態なら記録
        let token = self.accept_tokens[state as usize];
        if token != 0xFFFF {
            last_match = Some((i + 1, token));
        }
    }

    last_match.map(|(length, token_id)| DfaMatch { length, token_id })
}
```

### ポイント

1. **`&byte`でパターンマッチ**: 参照を外して値を取得
2. **境界保証**: `byte as usize` は 0-255 なので `byte_class[256]` は安全
3. **Option で最長マッチ**: 最後に受理した位置を記録

---

## 9.4 オペコードディスパッチ

### 実行関数

```rust
// opcodes.rsより
pub fn execute(vm: &mut VmState, opcode: u8, arg: u32) -> (VmResult, Option<EmitResult>) {
    match opcode {
        OP_MARK => {
            vm.mark = vm.pos;
            vm.ip += 1;
            (VmResult::Continue, None)
        }
        OP_DFA_RUN => {
            let dfa_idx = arg as usize;
            if dfa_idx >= vm.prog.dfa_tables.len() {
                vm.error = Some("Invalid DFA index");
                return (VmResult::Halt, None);
            }

            let dfa = &vm.prog.dfa_tables[dfa_idx];
            let bytes = vm.remaining_bytes();

            if let Some(m) = dfa.run(bytes) {
                vm.pos += m.length;
                vm.last_match_len = m.length;
                vm.last_token_id = m.token_id;
                vm.failed = false;
            } else {
                vm.failed = true;
            }
            vm.ip += 1;
            (VmResult::Continue, None)
        }
        OP_EMIT => {
            let token_id = arg as u16;
            let start = vm.mark;
            let length = vm.pos - vm.mark;

            vm.ip += 1;
            (VmResult::Emit, Some(EmitResult { token_id, start, length }))
        }
        OP_JUMP => {
            vm.ip = arg;
            (VmResult::Continue, None)
        }
        OP_JUMP_IF_FAIL => {
            if vm.failed {
                vm.ip = arg;
            } else {
                vm.ip += 1;
            }
            (VmResult::Continue, None)
        }
        // ... 他のオペコード
        _ => {
            vm.error = Some("Unknown opcode");
            (VmResult::Halt, None)
        }
    }
}
```

### ポイント

1. **大きなmatch式**: 全オペコードを網羅
2. **状態変更**: `vm.pos`, `vm.ip` などを更新
3. **結果タプル**: 継続/発行/終了 を明確に返す

---

## 9.5 トークン収集パターン

### バッチ収集

```rust
// vm.rsより
pub fn collect_tokens(
    prog: &CompiledProgram,
    bytes: &[u8],
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    let mut vm = VmState::new(prog, bytes);
    let mut tokens = Vec::new();

    loop {
        match step(&mut vm) {
            StepResult::Emit(emit) => {
                // トークンフィルタリング
                if emit.length > 0 && is_valid_token_id(emit.token_id) {
                    tokens.push((emit.token_id, emit.start, emit.length));
                }
            }
            StepResult::Halt => {
                // エラーチェック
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

### イテレータパターン

```rust
pub struct TokenIterator<'a> {
    vm: VmState<'a>,
    done: bool,
}

impl<'a> Iterator for TokenIterator<'a> {
    type Item = (u16, usize, usize);

    fn next(&mut self) -> Option<Self::Item> {
        if self.done {
            return None;
        }

        loop {
            match step(&mut self.vm) {
                StepResult::Emit(emit) => {
                    if emit.length > 0 && is_valid_token_id(emit.token_id) {
                        return Some((emit.token_id, emit.start, emit.length));
                    }
                    // フィルタリングで除外されたら続行
                }
                StepResult::Halt => {
                    self.done = true;
                    return None;
                }
            }
        }
    }
}
```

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
