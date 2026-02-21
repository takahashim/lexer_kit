# 第4章: 標準コレクション

[← 第3章](./03-ownership.md) | [目次](./README.md) | [第5章 →](./05-error-handling.md)

---

## この章で学ぶこと

- Vec（可変長配列）
- String と &str
- スライス `&[T]`
- LexerKitでのバイト列処理

---

## 4.1 Vec: 可変長配列

Vecは最もよく使うコレクションです。Rubyの配列、Pythonのリストに相当します。

### 生成

```rust
// 空のVec
let mut v: Vec<i32> = Vec::new();

// 初期値あり（vec!マクロ）
let v = vec![1, 2, 3];

// 容量を指定（再割り当てを減らす）
let mut v = Vec::with_capacity(100);
```

### 基本的な操作

```rust
let mut v = vec![1, 2, 3];

// 末尾に追加
v.push(4);        // v is now [1, 2, 3, 4]

// 末尾から取り出し
let last = v.pop();  // last is Some(4)
```

### 安全なアクセス: `[]` vs `.get()`

`Vec`の要素にアクセスするには、主に2つの方法があります。

```rust
let v = vec![10, 20, 30];

// 1. インデックス記法 `[]`
let first = v[0]; // 10
// let non_existent = v[99]; // ❌ パニック！プログラムがクラッシュする

// 2. `.get()` メソッド
let first = v.get(0); // Some(&10)
let non_existent = v.get(99); // None
```

- **`[]`**: 指定したインデックスに要素がなければ**パニック**（プログラムがそのスreadでクラッシュ）します。「ここに要素があるはずだ」と確信できる場合にのみ使います。
- **`.get()`**: `Option<&T>` を返します。要素があれば `Some(&T)`、なければ `None` が返ります。これにより、`match` や `if let` を使って、要素がない場合も安全に処理できます。

> **原則として、`.get()` を使う方が安全で堅牢なコードになります。**

### `for`ループでのイテレーション

`for`ループで`Vec`を扱う場合、3つの方法があります。これは所有権と借用の重要な実践例です。

```rust
let mut v = vec![1, 2, 3];

// 1. 不変の借用 (`&v` または `.iter()`)
//    Vecの要素を読み取りたいが、変更はしない場合
for item in &v {
    // item は `&i32` 型
    println!("Item: {}", item);
}

// 2. 可変の借用 (`&mut v` または `.iter_mut()`)
//    Vecの要素をその場で変更したい場合
for item in &mut v {
    // item は `&mut i32` 型
    // `*` で参照をたどり（デリファレンス）、中の値を変更する
    *item *= 2;
}
println!("v after mut: {:?}", v); // [2, 4, 6]

// 3. 所有権のムーブ (`v` または `.into_iter()`)
//    Vecの所有権をループに渡し、各要素を消費したい場合
for item in v {
    // item は `i32` 型
    println!("Consuming item: {}", item);
}
// このループの後、`v`は所有権を失い、使えなくなる
// println!("{:?}", v); // ❌ エラー！
```

### LexerKitでの使用例

```rust
// トークンを収集
let mut tokens = Vec::new();

loop {
    match step(&mut vm) {
        StepResult::Emit(emit) => {
            tokens.push((emit.token_id, emit.start, emit.length));
        }
        StepResult::Halt => break,
    }
}
```

---

## 4.2 String と &str

### 2つの文字列型

| 型 | 所有 | 可変 | 用途 |
|----|------|------|------|
| `String` | する | 可能 | 文字列を構築・変更する |
| `&str` | しない | 不可 | 文字列を参照する |

```rust
// String: ヒープに確保、所有する
let mut s = String::from("hello");
s.push_str(", world!");

// &str: 文字列スライス（借用）
let slice: &str = "hello";  // 文字列リテラルは&str
let slice: &str = &s[0..5]; // Stringの一部を参照
```

### 相互変換

```rust
// &str → String
let s: String = "hello".to_string();
let s: String = String::from("hello");

// String → &str
let s = String::from("hello");
let slice: &str = &s;      // 全体を参照
let slice: &str = &s[0..2]; // 部分を参照
```

### なぜ関数の引数には `&str` を使うべきか？

**結論: `&str` を引数に取る関数は、`String` と `&str` の両方を受け取れるため、より柔軟で効率的だからです。**

```rust
// ✅ 良い: &strを受け取ることで、より多くの型に対応できる
fn greet(name: &str) {
    println!("Hello, {}!", name);
}

// 文字列リテラル(&str)を渡す
greet("world");

// Stringを渡す
let s = String::from("Rust");
greet(&s); // OK
```

`greet(&s)` の呼び出しでは、`&String` 型の引数が `&str` 型に自動的に変換されています。これは **型強制（Deref Coercion）** と呼ばれるRustの便利な機能です。

もし、関数が `String` を引数に取ってしまうと、呼び出し側は `String` を作るか `.clone()` する必要があり、非効率になる場合があります。

```rust
// ❌ 避けるべき例: Stringを受け取る
fn greet_bad(name: String) {
    println!("Hello, {}!", name);
}

greet_bad("world".to_string()); // わざわざStringを生成
// greet_bad(s); // sの所有権がムーブしてしまう
```

---

## 4.3 スライス `&[T]` — データのビュー

**スライス (`&[T]`)** は、`Vec<T>` や配列 `[T; N]` のような連続したデータの一部、または全体を、所有権を持たずに参照するための型です。データの「**ビュー（view）**」や「**ウィンドウ**」と考えると分かりやすいでしょう。

スライスは、開始点と長さを内部に持つポインタです。データそのものはコピーしないため、非常に軽量です。

### スライスの作り方

`&`と範囲指定 `[..]` を使って作ります。

```rust
let v = vec![10, 20, 30, 40, 50];

// Vec全体のスライス
let whole: &[i32] = &v;

// 部分スライス
let part: &[i32] = &v[1..4]; // インデックス1から4の手前まで -> [20, 30, 40]

// ..は省略可能
let from_start: &[i32] = &v[..3]; // 最初から -> [10, 20, 30]
let to_end: &[i32] = &v[2..];   // 最後まで -> [30, 40, 50]
```

### `&str` との関係

ここで重要なのが、**`&str` は `&[u8]` の特別な一種**であるということです。`&str`は、中身が常に有効なUTF-8であることが保証されたバイトスライスなのです。これが、`String` (実体は`Vec<u8>`) から `&str` を作れる理由です。

### Vecとスライス

```rust
let v = vec![1, 2, 3, 4, 5];

fn process(data: &[i32]) {
    for &item in data {
        println!("{}", item);
    }
}

process(&v);        // Vec全体
process(&v[1..3]);  // 部分スライス
```

### スライスの操作

```rust
let data = &[10, 20, 30, 40, 50];

// 長さ
let len = data.len();  // 5

// アクセス
let first = data[0];       // 10 （パニックの可能性）
let first = data.get(0);   // Some(&10) （安全）

// イテレーション
for (i, &value) in data.iter().enumerate() {
    println!("data[{}] = {}", i, value);
}

// 検索
let found = data.contains(&30);  // true
```

---

## 4.4 バイト列: `&[u8]`

LexerKitのようなパーサーや低レベルな処理では、`&str` のような文字列型ではなく、純粋なバイト列 `&[u8]` を直接扱うことがよくあります。

#### なぜバイト列を扱うのか？
- **パフォーマンス**: UTF-8の文字境界を意識する必要がなく、1バイトずつ高速に処理できます。
- **柔軟性**: Shift_JISやEUC-JPなど、UTF-8以外の文字エンコーディングのファイルも扱えるようになります。
- **バイナリフォーマット**: テキストだけでなく、画像や実行ファイルのようなバイナリデータも同じように扱えます。

`&[u8]` は、単なる `u8` のスライスです。前節で学んだスライスの知識がそのまま使えます。

### 文字列からバイト列へ

```rust
let s = "hello";
let bytes: &[u8] = s.as_bytes();  // [104, 101, 108, 108, 111]

// バイト列リテラル
let bytes: &[u8] = b"hello";  // 同じ結果
```

### バイト列の操作

```rust
fn process_bytes(bytes: &[u8]) {
    // 長さ
    let len = bytes.len();

    // 個別のバイトにアクセス
    if len > 0 {
        let first = bytes[0];
        let first_safe = bytes.get(0);  // Option<&u8>
    }

    // 部分スライス
    if len >= 3 {
        let first_three = &bytes[0..3];
        let rest = &bytes[3..];
    }

    // イテレーション
    for &byte in bytes {
        if byte == b'a' {
            println!("Found 'a'!");
        }
    }
}
```

### LexerKitでの使用パターン

```rust
pub struct VmState<'a> {
    pub bytes: &'a [u8],  // 入力全体への参照
    pub pos: usize,       // 現在位置
}

impl<'a> VmState<'a> {
    // 現在位置以降のバイト列を取得
    pub fn remaining_bytes(&self) -> &'a [u8] {
        &self.bytes[self.pos..]
    }

    // 現在のバイトを取得（EOFならNone）
    pub fn current_byte(&self) -> Option<u8> {
        // .get() は Option<&u8> を返す
        // u8 はCopyトレイトを持つので、.copied()で中の値を取り出し
        // Option<u8> に変換できる
        self.bytes.get(self.pos).copied()
    }

    // EOFチェック
    pub fn is_eof(&self) -> bool {
        self.pos >= self.bytes.len()
    }
}
```

#### ポイント
- `&self.bytes[self.pos..]` でコピーなしに部分スライスを取得
- `.get()` で安全にアクセス（範囲外ならNone）
- `.copied()` で `Option<&u8>` を `Option<u8>` に変換

---

## 4.5 イテレータ — ゼロコストな抽象化

イテレータは、コレクションの要素を一つずつ処理するための仕組みです。Rustのイテレータは**遅延評価 (lazy)** であり、`.collect()` や `.sum()` のような「終端メソッド」が呼ばれるまで、実際には何も処理を行いません。

### ゼロコスト抽象化

`.map()` や `.filter()` のようなメソッドチェーンは、一見すると高コストに見えるかもしれません。しかし、Rustコンパイラはこれらのチェーンを非常に効率的な一つのループに最適化します。そのため、手で書いたループと全く同等のパフォーマンスを、より高い可読性と安全性で実現できます。これが**ゼロコスト抽象化**です。

### 3種類のイテレータ

`for`ループの時と同じく、イテレータを生成するメソッドも3種類あります。

1.  **`.iter()`**:
    - 要素の**不変参照 (`&T`)** を生成するイテレータ。
    - コレクションを読み取るだけの場合に使う。
    - `for item in &collection` と同じ。

2.  **`.iter_mut()`**:
    - 要素の**可変参照 (`&mut T`)** を生成するイテレータ。
    - コレクションの要素をその場で変更する場合に使う。
    - `for item in &mut collection` と同じ。

3.  **`.into_iter()`**:
    - 要素の**所有権 (`T`)** を奪うイテレータ。
    - コレクション自体を消費してしまう。
    - `for item in collection` と同じ。

```rust
let v = vec![1, 2, 3];

// .iter() -> &i32
let sum_of_squares: i32 = v.iter().map(|&x| x * x).sum();

// .into_iter() -> i32
// この後 v は使えなくなる
let strings: Vec<String> = v.into_iter().map(|x| x.to_string()).collect();
```

### よく使うメソッド

| メソッド | 説明 |
|----------|------|
| `.iter()` | 不変参照のイテレータ |
| `.iter_mut()` | 可変参照のイテレータ |
| `.into_iter()` | 所有権を取るイテレータ |
| `.enumerate()` | インデックス付きイテレータ |
| `.map(f)` | 各要素にfを適用 |
| `.filter(p)` | 条件pに合う要素だけ |
| `.find(p)` | 条件pに合う最初の要素 |
| `.collect()` | コレクションに収集 |
| `.count()` | 要素数をカウント |
| `.sum()` | 合計 |

### LexerKitでの使用例

```rust
// DFA実行: バイト列をイテレート
for (i, &byte) in bytes.iter().enumerate() {
    let cls = self.byte_class[byte as usize];
    let idx = (state as usize) * self.class_count + (cls as usize);
    state = self.transitions[idx];

    // 受理状態なら記録
    let token = self.accept_tokens[state as usize];
    if token != 0xFFFF {
        last_match = Some((i + 1, token));
    }
}
```

---

## 4.6 この章のまとめ

✅ **Vec**
- 可変長配列、`vec![]` で生成
- `.push()`, `.pop()`, `.get()` で操作
- `&vec` でスライスとして借用

✅ **String と &str**
- `String`: 所有する可変文字列
- `&str`: 文字列スライス（借用）
- 関数の引数には `&str` を使う

✅ **スライス `&[T]`**
- 配列やVecの一部への参照
- コピーなしで部分を取り出せる
- `bytes[start..end]` で範囲指定

✅ **イテレータ**
- `.iter()`, `.map()`, `.filter()`, `.collect()`
- ゼロコスト: ループと同等の速度
- メソッドチェーンで関数型スタイル

---

## 確認問題

1. 次のコードの結果を予測してください:
   ```rust
   let v = vec![1, 2, 3];
   let slice = &v[1..];
   println!("{:?}", slice);
   ```

2. `&str` を受け取る関数に `String` を渡すにはどうしますか？

3. 次のコードを完成させてください:
   ```rust
   let bytes = b"hello world";
   // 最初の5バイトを取得
   let first_five = ???;
   ```

<details>
<summary>回答を見る</summary>

1. **`[2, 3]`** が出力されます。`[1..]` はインデックス1以降のスライス。

2. **`&` を付ける**:
   ```rust
   let s = String::from("hello");
   greet(&s);  // &String は &str に自動変換される
   ```

3. **スライス記法を使う**:
   ```rust
   let first_five = &bytes[0..5];  // または &bytes[..5]
   ```

</details>

---

[← 第3章](./03-ownership.md) | [目次](./README.md) | [第5章: エラー処理 →](./05-error-handling.md)
