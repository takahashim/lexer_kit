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

### 操作

```rust
let mut v = vec![1, 2, 3];

// 追加
v.push(4);        // [1, 2, 3, 4]

// 取り出し（末尾から）
let last = v.pop();  // Some(4)

// アクセス
let first = v[0];    // 1 （パニックの可能性）
let first = v.get(0); // Some(&1) （安全）

// 長さ
let len = v.len();   // 3
```

### イテレーション

```rust
let v = vec![1, 2, 3];

// 不変参照でイテレート
for item in &v {
    println!("{}", item);
}

// 可変参照でイテレート
let mut v = vec![1, 2, 3];
for item in &mut v {
    *item *= 2;  // 各要素を2倍
}
// v は [2, 4, 6]

// 所有権を消費してイテレート
for item in v {
    println!("{}", item);
}
// v はもう使えない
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

### 関数の引数には `&str` を使う

```rust
// ✅ 良い: &strを受け取る
fn greet(name: &str) {
    println!("Hello, {}!", name);
}

greet("world");              // &str を渡せる
greet(&String::from("Rust")); // Stringも&strに変換できる

// ❌ 避ける: Stringを受け取る
fn greet_bad(name: String) {
    println!("Hello, {}!", name);
}
// 呼び出すたびにcloneが必要になることがある
```

---

## 4.3 スライス `&[T]`

スライスは配列やVecの一部（または全体）への参照です。

### 基本

```rust
let arr = [1, 2, 3, 4, 5];

// 配列全体のスライス
let slice: &[i32] = &arr;

// 部分スライス
let slice: &[i32] = &arr[1..4];  // [2, 3, 4]
let slice: &[i32] = &arr[2..];   // [3, 4, 5]
let slice: &[i32] = &arr[..3];   // [1, 2, 3]
```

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

LexerKitでは入力をバイト列 `&[u8]` として扱います。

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
        self.bytes.get(self.pos).copied()
    }

    // EOFチェック
    pub fn is_eof(&self) -> bool {
        self.pos >= self.bytes.len()
    }
}
```

**ポイント**:
- `&self.bytes[self.pos..]` でコピーなしに部分スライスを取得
- `.get()` で安全にアクセス（範囲外ならNone）
- `.copied()` で `Option<&u8>` を `Option<u8>` に変換

---

## 4.5 イテレータ

Rustのイテレータはゼロコスト抽象化の代表例です。

### 基本

```rust
let v = vec![1, 2, 3, 4, 5];

// map: 各要素を変換
let doubled: Vec<i32> = v.iter()
    .map(|x| x * 2)
    .collect();
// [2, 4, 6, 8, 10]

// filter: 条件に合う要素だけ
let evens: Vec<i32> = v.iter()
    .filter(|x| *x % 2 == 0)
    .copied()
    .collect();
// [2, 4]

// チェーン
let result: i32 = v.iter()
    .filter(|x| *x % 2 == 0)
    .map(|x| x * x)
    .sum();
// 4 + 16 = 20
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
