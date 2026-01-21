# 付録: Rust構文早見表

[← 第10章](./10-next-steps.md) | [目次](./README.md)

---

LexerKitのコードを読む際に参照できる、Rust構文のクイックリファレンスです。

---

## 変数と型

```rust
// 不変束縛
let x = 5;

// 可変束縛
let mut y = 5;
y = 6;

// 型注釈
let z: i32 = 10;
let s: &str = "hello";

// 基本型
let a: i32 = -42;      // 符号付き32ビット整数
let b: u32 = 42;       // 符号なし32ビット整数
let c: usize = 100;    // ポインタサイズ（配列インデックス用）
let d: bool = true;    // 真偽値
let e: char = 'あ';    // Unicode文字
let f: f64 = 3.14;     // 64ビット浮動小数点
```

---

## 関数

```rust
// 基本形
fn add(a: i32, b: i32) -> i32 {
    a + b  // 最後の式が戻り値（セミコロンなし）
}

// 戻り値なし
fn greet(name: &str) {
    println!("Hello, {}!", name);
}

// 早期リターン
fn check(x: i32) -> bool {
    if x < 0 {
        return false;
    }
    true
}
```

---

## 構造体とメソッド

```rust
// 構造体定義
struct Point {
    x: i32,
    y: i32,
}

// メソッド定義
impl Point {
    // コンストラクタ
    fn new(x: i32, y: i32) -> Self {
        Self { x, y }
    }

    // 不変メソッド
    fn length(&self) -> f64 {
        ((self.x.pow(2) + self.y.pow(2)) as f64).sqrt()
    }

    // 可変メソッド
    fn move_by(&mut self, dx: i32, dy: i32) {
        self.x += dx;
        self.y += dy;
    }
}

// 使用
let mut p = Point::new(3, 4);
println!("{}", p.length());
p.move_by(1, 1);
```

---

## enum とパターンマッチ

```rust
// enum定義
enum Status {
    Success,
    Error(String),
}

// パターンマッチ
match status {
    Status::Success => println!("成功"),
    Status::Error(msg) => println!("エラー: {}", msg),
}

// if let（単一パターン）
if let Status::Error(msg) = status {
    println!("エラー: {}", msg);
}

// 標準enum
enum Option<T> { Some(T), None }
enum Result<T, E> { Ok(T), Err(E) }
```

---

## Option と Result

```rust
// Option
let opt: Option<i32> = Some(42);
let opt: Option<i32> = None;

// unwrap系
opt.unwrap()           // Some→値、None→パニック
opt.unwrap_or(0)       // Some→値、None→デフォルト
opt.unwrap_or_else(|| compute())

// map
let doubled = opt.map(|n| n * 2);

// Result
let result: Result<i32, String> = Ok(42);
let result: Result<i32, String> = Err("失敗".into());

// ?演算子（エラー伝播）
fn process() -> Result<i32, Error> {
    let x = may_fail()?;  // Errなら即座にreturn
    Ok(x * 2)
}
```

---

## コレクション

```rust
// Vec
let mut v = vec![1, 2, 3];
v.push(4);
let first = v[0];         // パニックの可能性
let first = v.get(0);     // Option<&i32>

// String と &str
let s = String::from("hello");  // 所有
let slice: &str = &s;           // 借用
let slice: &str = "hello";      // リテラル

// スライス
let arr = [1, 2, 3, 4, 5];
let slice = &arr[1..4];   // [2, 3, 4]
let slice = &arr[2..];    // [3, 4, 5]
let slice = &arr[..3];    // [1, 2, 3]

// バイト列
let bytes: &[u8] = b"hello";
let bytes = s.as_bytes();
```

---

## 制御構文

```rust
// if式
let sign = if x > 0 { "正" } else { "負" };

// ループ
loop {
    if done { break; }
}

while x < 10 {
    x += 1;
}

for i in 0..10 {
    println!("{}", i);
}

for item in &vec {
    println!("{}", item);
}

for (i, &item) in vec.iter().enumerate() {
    println!("{}: {}", i, item);
}

// break with value
let result = loop {
    if found {
        break value;
    }
};
```

---

## 所有権と借用

```rust
// ムーブ
let s1 = String::from("hello");
let s2 = s1;  // s1は無効化

// コピー（数値型など）
let n1 = 42;
let n2 = n1;  // コピー、両方使える

// 不変借用
fn read(s: &String) { }
read(&s);  // sはまだ使える

// 可変借用
fn modify(s: &mut String) { }
modify(&mut s);

// ライフタイム
fn longest<'a>(x: &'a str, y: &'a str) -> &'a str {
    if x.len() > y.len() { x } else { y }
}

// 構造体のライフタイム
struct Holder<'a> {
    data: &'a [u8],
}
```

---

## モジュール

```rust
// モジュール宣言
mod vm;        // vm.rs を読み込む
mod utils;     // utils.rs または utils/mod.rs

// インポート
use crate::vm::step;
use super::helper;
use std::collections::HashMap;

// 公開
pub fn public_fn() { }
pub struct PublicStruct { }
pub(crate) fn crate_only() { }
```

---

## イテレータ

```rust
let v = vec![1, 2, 3, 4, 5];

// チェーン
let result: Vec<i32> = v.iter()
    .filter(|&x| x % 2 == 0)
    .map(|x| x * x)
    .collect();

// よく使うメソッド
.iter()           // 不変参照イテレータ
.iter_mut()       // 可変参照イテレータ
.into_iter()      // 所有権イテレータ
.enumerate()      // (index, value)
.map(f)           // 変換
.filter(p)        // フィルタ
.find(p)          // 検索
.collect()        // コレクションに収集
.count()          // 個数
.sum()            // 合計
```

---

## 属性とマクロ

```rust
// 属性
#[derive(Debug, Clone)]  // 自動実装
#[inline]                // インライン化ヒント
#[cfg(test)]             // 条件付きコンパイル

// マクロ
println!("Hello, {}!", name);
format!("value: {}", x);
vec![1, 2, 3];
panic!("error!");
assert!(condition);
assert_eq!(a, b);
```

---

## unsafe

```rust
// unsafeブロック
unsafe {
    // 生ポインタのデリファレンス
    let x = *raw_ptr;

    // unsafe関数呼び出し
    some_ffi_function();

    // uncheckedアクセス
    let byte = *bytes.get_unchecked(i);
}

// unsafe関数
unsafe fn dangerous() { }
```

---

## FFI (Ruby拡張)

```rust
// magnus（高レベル）
use magnus::{Ruby, Error};

#[magnus::wrap(class = "MyClass")]
struct MyClass { value: i32 }

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // クラス定義
}

// rb-sys（低レベル）
use rb_sys;

unsafe {
    let arr = rb_sys::rb_ary_new();
    rb_sys::rb_ary_push(arr, rb_sys::rb_int2inum(42));
}
```

---

## 型変換

```rust
// asキャスト
let x: i32 = 42;
let y: u64 = x as u64;

// from/into
let s: String = String::from("hello");
let s: String = "hello".into();

// parse
let n: i32 = "42".parse().unwrap();
let n: i32 = "42".parse::<i32>()?;
```

---

## よく見るパターン

```rust
// if let Some
if let Some(value) = option {
    use_value(value);
}

// while let
while let Some(item) = iterator.next() {
    process(item);
}

// ? での早期リターン
let value = operation()?;

// match でのタプル
match (a, b) {
    (Some(x), Some(y)) => x + y,
    _ => 0,
}

// 構造体の更新構文
let p2 = Point { x: 10, ..p1 };
```

---

[← 第10章](./10-next-steps.md) | [目次](./README.md)
