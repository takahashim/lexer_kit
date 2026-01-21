# 第7章: パフォーマンスと安全性

[← 第6章](./06-modules.md) | [目次](./README.md) | [第8章 →](./08-ffi.md)

---

## この章で学ぶこと

- ゼロコスト抽象化
- 境界チェック
- `unsafe` の使い方
- インライン化

---

## 7.1 ゼロコスト抽象化

Rustの設計原則:「使わないものにコストを払わない、使うものにはこれ以上最適化の余地がない」

### イテレータの例

```rust
// 高レベルな書き方
let sum: i32 = (0..1000)
    .filter(|x| x % 2 == 0)
    .map(|x| x * x)
    .sum();

// コンパイル後は以下と同等の速度
let mut sum = 0;
for x in 0..1000 {
    if x % 2 == 0 {
        sum += x * x;
    }
}
```

コンパイラが最適化を行い、中間のイテレータオブジェクトは生成されません。

### Option の例

```rust
// Option<&T> は参照と同じサイズ
let opt: Option<&i32> = Some(&42);

// メモリレイアウト:
// Some(&42) → 実際のポインタ値
// None      → null (0)
```

`Option<&T>` は追加のフラグを持たず、null ポインタを None として再利用します。

### LexerKitでの活用

```rust
// イテレータチェーンでDFA実行
for (i, &byte) in bytes.iter().enumerate() {
    let cls = self.byte_class[byte as usize];
    // ...
}
// 手書きのforループと同等の速度
```

---

## 7.2 境界チェック

### 自動境界チェック

Rustは配列アクセス時に自動で境界チェックを行います:

```rust
let v = vec![1, 2, 3];
let x = v[10];  // panic! (index out of bounds)
```

### 安全なアクセス

```rust
let v = vec![1, 2, 3];

// get(): 範囲外ならNoneを返す
if let Some(&value) = v.get(10) {
    println!("{}", value);
} else {
    println!("範囲外");
}
```

### 境界チェックを省略する

パフォーマンスクリティカルな場面では、境界チェックを省略できます:

```rust
let v = vec![1, 2, 3];

// unsafe: 境界チェックなし
let x = unsafe { *v.get_unchecked(0) };
```

**⚠️ 注意**: 範囲外アクセスは未定義動作になります。

### LexerKitでのパターン

```rust
// 安全なパターン: 先に境界をチェック
pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
    for (i, &byte) in bytes.iter().enumerate() {
        // byte_class は256要素で固定サイズ
        // byte as usize は 0-255 なので境界内が保証
        let cls = self.byte_class[byte as usize];

        // idx の境界チェック
        let idx = (state as usize) * (self.class_count as usize) + (cls as usize);
        if idx >= self.transitions.len() {
            break;  // 安全に終了
        }
        state = self.transitions[idx];
    }
    // ...
}
```

---

## 7.3 `unsafe` の理解

### unsafe とは

`unsafe` は「私がこのコードの安全性を保証する」という宣言です。

```rust
// unsafe が必要な操作
unsafe {
    // 1. 生ポインタのデリファレンス
    let x = *raw_ptr;

    // 2. unsafe な関数の呼び出し
    some_unsafe_fn();

    // 3. 静的可変変数へのアクセス
    STATIC_MUT += 1;

    // 4. unsafe なトレイトの実装
    // 5. union のフィールドアクセス
}
```

### unsafe は「悪」ではない

`unsafe` は:
- ❌ 「安全性を無視する」ではない
- ✅ 「コンパイラに代わって私が安全性を保証する」

```rust
// 安全な境界を作るパターン
pub fn get(&self, index: usize) -> Option<i32> {
    if index >= self.len {
        return None;  // 境界チェック
    }
    // 内部でunsafeを使っても、外部からは安全
    Some(unsafe { *self.data.get_unchecked(index) })
}
```

### LexerKitでの unsafe 使用

```rust
// FFI: Ruby C API の呼び出し
unsafe {
    let result = rb_sys::rb_funcall(
        klass,
        rb_sys::rb_intern(c"create".as_ptr()),
        2,
        program_value,
        input_value,
    );
}

// VALUE の型変換
let handle: &RustHandle = unsafe {
    let value: Value = std::mem::transmute(handle_value);
    TryConvert::try_convert(value)?
};
```

---

## 7.4 インライン化

### `#[inline]` 属性

```rust
// コンパイラへのヒント
#[inline]
fn small_function(x: i32) -> i32 {
    x * 2
}

// 強制的にインライン化
#[inline(always)]
fn critical_function(x: i32) -> i32 {
    x * 2
}

// インライン化禁止
#[inline(never)]
fn large_function() {
    // ...
}
```

### LexerKitでの使用

```rust
impl<'a> VmState<'a> {
    #[inline]
    pub fn remaining_bytes(&self) -> &'a [u8] {
        &self.bytes[self.pos..]
    }

    #[inline]
    pub fn current_byte(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }
}
```

頻繁に呼び出される小さな関数に `#[inline]` を付けることで、関数呼び出しのオーバーヘッドを削減できます。

---

## 7.5 メモリレイアウト

### 構造体のサイズ

```rust
use std::mem::size_of;

// 基本型
size_of::<i32>();    // 4バイト
size_of::<u64>();    // 8バイト
size_of::<usize>(); // 8バイト (64-bit)

// 参照
size_of::<&i32>();   // 8バイト (ポインタサイズ)
size_of::<&[u8]>();  // 16バイト (ポインタ + 長さ)

// Option
size_of::<Option<&i32>>();  // 8バイト (null最適化)
size_of::<Option<i32>>();   // 8バイト (フラグ + パディング + 値)
```

### repr属性

```rust
// C言語互換のメモリレイアウト
#[repr(C)]
struct CCompatible {
    a: i32,
    b: i64,
}

// パディングなし
#[repr(packed)]
struct Packed {
    a: u8,
    b: u32,
}
```

### LexerKitでのInstruction

```rust
pub struct Instruction {
    pub opcode: u8,   // 1バイト
    pub arg_hi: u8,   // 1バイト
    pub arg_mid: u8,  // 1バイト
    pub arg_lo: u8,   // 1バイト
}
// 合計: 4バイト、パディングなし
```

---

## 7.6 この章のまとめ

✅ **ゼロコスト抽象化**
- イテレータはループと同等の速度
- `Option<&T>` は生ポインタと同じサイズ
- 抽象化のオーバーヘッドなし

✅ **境界チェック**
- デフォルトで自動チェック（安全）
- `.get()` で安全に Option を取得
- `get_unchecked()` で省略可能（unsafe）

✅ **`unsafe`**
- 「私が安全性を保証する」宣言
- FFI、生ポインタ、unchecked操作に必要
- 安全な境界を作ってカプセル化

✅ **インライン化**
- `#[inline]` でヒント
- 小さな関数の呼び出しオーバーヘッド削減

---

## 確認問題

1. 次のコードで `v[10]` にアクセスするとどうなりますか？
   ```rust
   let v = vec![1, 2, 3];
   let x = v[10];
   ```

2. `unsafe` ブロックが必要なのはどのような場合ですか？3つ挙げてください。

3. `Option<&T>` がポインタと同じサイズなのはなぜですか？

<details>
<summary>回答を見る</summary>

1. **パニックする**（`index out of bounds` エラー）。Rustは境界チェックを行うため、範囲外アクセスはパニックになります。

2.
   - 生ポインタのデリファレンス
   - unsafe な関数（C関数など）の呼び出し
   - `get_unchecked()` などの境界チェックをスキップする操作
   - 静的可変変数へのアクセス
   - union のフィールドアクセス

3. **null最適化**によります。`Option<&T>` は参照型なので null を取り得ます。コンパイラは null を `None` として使い、`Some(&T)` は有効なポインタ値を持ちます。追加のフラグは不要です。

</details>

---

[← 第6章](./06-modules.md) | [目次](./README.md) | [第8章: FFIとRuby拡張 →](./08-ffi.md)
