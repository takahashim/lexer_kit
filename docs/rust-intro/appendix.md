# 付録: Rust構文早見表

[← 第10章](./10-next-steps.md) | [目次](./README.md)

---

LexerKitのコードを読む際に参照できる、Rust構文のクイックリファレンスです。

---

## 変数と型 (`let`, `mut`, 型推論)

```rust
// 不変束縛: デフォルトは不変 (immutable)。値の変更はできない
let x = 5;
// x = 6; // ❌ コンパイルエラー

// 可変束縛: `mut` を付けると値の変更が可能 (mutable)
let mut y = 5;
y = 6; // ✅ OK

// 型注釈: Rustは型推論が強力だが、明示的な注釈も可能
let z: i32 = 10;
let s: &str = "hello"; // 文字列スライス

// 主な基本型（数値型は第2章参照）
let a: i32 = -42;      // 符号付き32ビット整数 (Signed 32-bit integer)
let b: u32 = 42;       // 符号なし32ビット整数 (Unsigned 32-bit integer)
let c: usize = 100;    // ポインタサイズ整数 (配列インデックスなどに利用)
let d: bool = true;    // 真偽値 (Boolean)
let e: char = 'あ';    // Unicode文字 (Character)
let f: f64 = 3.14;     // 64ビット浮動小数点数 (64-bit floating point)
```
> **ポイント**: Rustの変数はデフォルトで不変です。これは安全性を高め、コードの意図を明確にする重要な特徴です（第2章参照）。

---

## 関数 (引数、戻り値、式指向)

```rust
// 基本形: 引数と戻り値の型は明示。最後の式が戻り値になる (セミコロンなし)
fn add(a: i32, b: i32) -> i32 {
    a + b
}

// 戻り値なしの関数: 実際はユニット型 `()` を返す
fn greet(name: &str) {
    println!("Hello, {}!", name);
}

// 早期リターン: `return` キーワードは関数を途中で抜ける際に利用
fn check_positive(x: i32) -> bool {
    if x <= 0 {
        return false; // xが0以下ならここで関数を終了
    }
    true // それ以外ならtrueを返す
}
```
> **ポイント**: Rustは**式指向言語**です。ほとんどのコードブロックが値を返す「式」として扱われ、関数の最後の式が自動的に戻り値となります（第2章参照）。

---

## 構造体 (`struct`) とメソッド (`impl`)

構造体は関連するデータをまとめるためのカスタムデータ型です。`impl` ブロックを使って、その構造体に関連する関数（メソッドや関連関数）を定義します。

```rust
// #[derive(Debug)] を付けると、`{:?}` 形式で構造体の内容を表示可能に
#[derive(Debug)]
struct Point {
    x: i32, // フィールド
    y: i32,
}

impl Point {
    // 関連関数 (Self を引数に取らない) - 慣習的にコンストラクタ `new` として使う
    fn new(x: i32, y: i32) -> Self { // `Self` は `Point` を指す
        Self { x, y } // フィールド初期化のショートハンド
    }

    // メソッド (不変参照 `&self` を取る) - フィールドを読み取るが変更しない
    fn length(&self) -> f64 {
        ((self.x.pow(2) + self.y.pow(2)) as f64).sqrt()
    }

    // メソッド (可変参照 `&mut self` を取る) - フィールドを変更できる
    fn move_by(&mut self, dx: i32, dy: i32) {
        self.x += dx;
        self.y += dy;
    }
}

// 使用例
let mut p = Point::new(3, 4);
println!("初期位置: {:?}", p); // #[derive(Debug)] のおかげで表示可能
println!("長さ: {}", p.length());
p.move_by(1, 1);
println!("移動後: {:?}", p);
```
> **ポイント**: `&self` と `&mut self` の違いは、Rustの借用システムにおける「読み取り専用」と「読み書き可能」のアクセス権に対応します（第3章参照）。

---

## enum とパターンマッチ (`match`, `if let`)

`enum` (列挙型) は、値が取りうる複数の状態を表現するための強力な型です。各バリアントはデータを持つことができます。パターンマッチングは、`enum` の値を安全かつ網羅的に処理するためのRustの主要な機能です。

```rust
// enum定義: 各バリアントが異なるデータを持つことができる (代数的データ型)
enum Message {
    Quit,                       // データなし
    Move { x: i32, y: i32 },    // 匿名構造体のようなデータ
    Write(String),              // String型を持つ
    ChangeColor(i32, i32, i32), // 複数の値を持つ
}

let msg = Message::Move { x: 10, y: 20 };

// `match` 式: `enum` の全バリアントを網羅的に処理
match msg {
    Message::Quit => println!("アプリケーションを終了します"),
    Message::Move { x, y } => println!("{}方向に{}、{}方向に{}移動します", x, y),
    Message::Write(text) => println!("メッセージ: {}", text),
    Message::ChangeColor(r, g, b) => println!("色をR:{}, G:{}, B:{}に変更します", r, g, b),
}

// `if let`: 特定のパターンのみを処理し、それ以外を無視する場合
if let Message::Write(text) = msg {
    println!("`if let` でメッセージを受信: {}", text);
} else {
    println!("`if let` で指定した以外のメッセージです");
}

// Rustの標準ライブラリで多用される重要な enum（第5章参照）
// Option<T>: 値がある (Some(T)) か、ない (None) か
// Result<T, E>: 処理が成功した (Ok(T)) か、失敗した (Err(E)) か
```
> **ポイント**: `match` 式は網羅的であるため、すべてのパターンを処理しなければコンパイルエラーになります。これにより、`enum` の新しいバリアントが追加された際に処理漏れを防ぎ、安全性を高めます（第2章参照）。

---

## `Option<T>` と `Result<T, E>` (安全なエラー処理)

Rustでは `null` や例外の代わりに、`Option` と `Result` という二つのenumを用いて値の有無とエラーを明示的に扱います。これにより、コンパイル時にエラーの取り扱いを強制し、実行時エラーを未然に防ぎます。

### `Option<T>`: 値があるか、ないか (第5章参照)

```rust
let opt_some: Option<i32> = Some(42); // 値がある場合
let opt_none: Option<i32> = None;     // 値がない場合

// 値の取り出し方:
let value_unwrapped = opt_some.unwrap();         // Some(T) → T, None → パニック (推奨されない)
let value_or_default = opt_none.unwrap_or(0);    // None ならデフォルト値 (0) を使用
let value_or_else = opt_none.unwrap_or_else(|| { /* 重い計算 */ 100 }); // None ならクロージャ実行

// `map`: Some の場合のみ中の値を変換
let doubled: Option<i32> = opt_some.map(|n| n * 2); // Some(84)
```
> **警告**: `.unwrap()` は `None` の場合にパニックを引き起こすため、テストやプロトタイプ以外での使用は避けるべきです。

### `Result<T, E>`: 成功か、失敗か (第5章参照)

```rust
// 成功した場合 (Ok) と失敗した場合 (Err)
let success: Result<i32, String> = Ok(42);
let failure: Result<i32, String> = Err("何らかの失敗".to_string());

// `?` 演算子: エラーを簡潔に伝播させる (第5章参照)
fn process_input(input: &str) -> Result<i32, String> {
    // `input.parse()` が Err を返したら、関数も Err を返して早期リターン
    let num = input.parse::<i32>().map_err(|e| e.to_string())?;
    Ok(num * 2)
}
```
> **ポイント**: `Option` と `Result` を適切に使うことで、コードの堅牢性と可読性が大幅に向上します。コンパイラがエラー処理の漏れを教えてくれるため、安全性が高いコードを書けます。

---

## コレクション (`Vec`, `String`, `&str`, スライス)

Rustの標準ライブラリが提供する、よく使われるコレクション型です。

### `Vec<T>`: 可変長配列 (第4章参照)

```rust
let mut v = vec![1, 2, 3]; // マクロ `vec![]` で初期化
v.push(4);                  // 末尾に要素を追加

// 要素へのアクセス:
let first_unsafe = v[0];         // インデックスアクセス: 範囲外だとパニック！
let first_safe = v.get(0);       // `.get()`: `Option<&T>` を返すので安全
```

### `String` と `&str`: 文字列 (第4章参照)

```rust
let s = String::from("hello");  // `String`: ヒープに確保される所有する文字列 (可変)
let slice: &str = &s;           // `&str`: `String` の一部（または全体）への借用 (不変)
let literal: &str = "hello";    // 文字列リテラルは `&'static str` 型
```
> **ポイント**: 関数が文字列を受け取る場合は、`String` でも `&str` でも受け取れるように、`&str` 型を使うのがRustの慣習です。

### スライス (`&[T]`, `&str`, `&[u8]`) (第4章参照)

配列や `Vec` の一部、または全体への**ビュー（参照）**です。データをコピーしないため高速です。

```rust
let arr = [1, 2, 3, 4, 5];
let whole_slice: &[i32] = &arr;     // 配列全体へのスライス
let part_slice = &arr[1..4];       // インデックス1から4の手前まで ([2, 3, 4])
let to_end_slice = &arr[2..];      // インデックス2から最後まで ([3, 4, 5])
let from_start_slice = &arr[..3];  // 最初からインデックス3の手前まで ([1, 2, 3])

// バイト列スライス: `&str` と同じく、`&[u8]` もスライス
let bytes_literal: &[u8] = b"hello"; // バイト列リテラル
let string_as_bytes: &[u8] = s.as_bytes(); // `String` からバイト列スライスを取得
```

---

## 制御構文 (`if`, `loop`, `while`, `for`)

Rustでプログラムの実行フローを制御するための構文です。

### `if` 式 (第2章参照)

```rust
let x = 5;
// `if` は式なので、値を返すことができる (三項演算子がない理由)
let sign = if x > 0 { "正" } else { "負" };

// `else if` も利用可能
if x > 0 {
    println!("正");
} else if x < 0 {
    println!("負");
} else {
    println!("ゼロ");
}
```

### ループ (第2章、第4章参照)

```rust
// `loop`: 無限ループ。`break` で明示的に脱出するまで繰り返す
let mut count = 0;
loop {
    count += 1;
    if count == 3 {
        break; // ループを抜ける
    }
}

// `while`: 条件が真の間ループ
let mut x = 0;
while x < 5 {
    x += 1;
}

// `for`: イテレータ (`Range`, `Vec` など) を使ったループ
for i in 0..5 { // 0, 1, 2, 3, 4 を順に処理
    println!("{}", i);
}

let numbers = vec![10, 20, 30];
for item in &numbers { // `Vec` の要素を不変参照でイテレート
    println!("Item: {}", item);
}

// `enumerate()` でインデックス付きでイテレート
for (i, &item) in numbers.iter().enumerate() {
    println!("numbers[{}] = {}", i, item);
}

// `loop` と `break` で値を返す
// let result = loop { // 仮の乱数生成 `rand::random` が必要
//     let random_num = 7;
//     if random_num % 7 == 0 {
//         break random_num; // ループの評価結果として値を返す
//     }
// };
```
> **ポイント**: `for` ループはイテレータと組み合わせて使うのがRustの基本です。`&` や `&mut` を使うことで、所有権をムーブせずに効率的にコレクションを処理できます。

---

## 所有権 (Ownership) と借用 (Borrowing) (Rustの根幹)

Rustの最もユニークな機能であり、安全性を保証する根幹の仕組みです。各値にはただ1つの「所有者」が存在し、所有者がスコープを抜けると値は解放されます。

### ムーブ (Move) とコピー (Copy) (第3章参照)

```rust
// ムーブ: Stringなどのヒープデータを持つ型は、代入で所有権が移動し、元の変数は無効化される
let s1 = String::from("hello");
let s2 = s1; // s1の所有権がs2にムーブ -> s1はもう使えない
// println!("{}", s1); // ❌ コンパイルエラー

// コピー: 整数型などのスタックデータのみの型は、代入で値がコピーされ、両方使える
let n1 = 42;
let n2 = n1; // n1の値がn2にコピー -> n1もn2も使える
```
> **ポイント**: 所有権が移動して元の変数が使えなくなるのが「ムーブ」、値が複製されて両方使えるのが「コピー」です。

### 借用 (Borrowing) と参照 (Reference) (第3章参照)

所有権をムーブせずに、一時的に値へのアクセス権を借りることを「借用」と呼びます。

```rust
// 不変借用: `&` を使う。同時にいくつでも存在でき、値を読み取れるが変更はできない
fn print_string(s: &String) { // sはStringへの不変参照
    println!("{}", s);
}
let original_s = String::from("world");
print_string(&original_s); // `original_s` を不変で借用として渡す
// print_string(&mut original_s); // ❌ `print_string` は不変借用しか受け付けない
println!("Original string is still: {}", original_s); // `original_s` はまだ使える

// 可変借用: `&mut` を使う。同時に1つだけ存在でき、値を読み書きできる
fn modify_string(s: &mut String) { // sはStringへの可変参照
    s.push_str("!!!");
}
let mut mutable_s = String::from("hello"); // 可変にするため `mut` が必要
modify_string(&mut mutable_s); // `mutable_s` を可変で借用として渡す
println!("Modified string: {}", mutable_s);
```

### ライフタイム (Lifetimes) (第3章参照)

参照が有効である期間を示す概念です。コンパイラが参照がダングリングポインタにならないことを保証するために利用します。

```rust
// 関数シグネチャでのライフタイム注釈: 戻り値の参照のライフタイムが、
// 引数の参照のライフタイムに依存することを示す
fn longest<'a>(x: &'a str, y: &'a str) -> &'a str {
    if x.len() > y.len() { x } else { y }
}

// 構造体でのライフタイム注釈: 構造体が参照を保持する場合、その参照の有効期間を示す
struct DataHolder<'a> {
    data: &'a [u8], // `data` は `'a` の間有効な `&[u8]` を参照する
}
```
> **ポイント**: ほとんどの場合、ライフタイムはRustコンパイラが自動で推論するため、明示的に書く必要はありません。

---

## モジュール (`mod`, `use`, `pub`) (第6章参照)

Rustのコードは「クレート」という単位で管理され、その内部は「モジュール」と呼ばれる階層構造で整理されます。

### `mod`: モジュールの宣言と定義

`mod` は、モジュールを定義したり、別ファイルに書かれたモジュールを読み込んだりする際に使われます。

```rust
// `mod` キーワードで、現在のモジュール内に `network` という子モジュールを宣言
// この宣言により、コンパイラは `network.rs` または `network/mod.rs` ファイルを探す
mod network;

// インラインでのモジュール定義も可能
mod utils {
    fn internal_helper() {} // デフォルトでプライベート
    pub fn public_utility() {} // `pub` で公開
}
```

### `use`: パスをスコープに持ち込む

`use` キーワードを使うと、モジュール内のアイテム（関数、構造体、enumなど）のフルパスを書かずに、簡潔な名前で参照できるようになります。

```rust
// 絶対パス: クレートのルート (`crate`) から始まる
use crate::network::request;
// `network::request` を `request` という名前で現在のスコープに持ち込む

// 相対パス: `super` (親モジュール) や `self` (現在のモジュール) から始まる
use super::another_module::some_function;

// 外部クレートのアイテムをインポート
use std::collections::HashMap;

// グロブパターンで複数のアイテムをインポート
use crate::utils::{public_utility, internal_helper}; // `internal_helper` は `pub` でないのでエラー
// use crate::utils::*; // モジュール内の全ての公開アイテムをインポート (非推奨の場合あり)
```

### `pub`: 可視性の制御

アイテム（関数、構造体、モジュールなど）はデフォルトでプライベートです。`pub` を付けることで公開範囲を制御できます。

```rust
pub fn public_function() {}             // クレートの外部からもアクセス可能
pub(crate) fn crate_only_function() {} // 同じクレート内でのみアクセス可能
pub(super) fn parent_only_function() {} // 親モジュール内でのみアクセス可能

pub struct PublicData {
    pub id: u32,       // フィールドも `pub` で公開が必要
    name: String,      // プライベートフィールド
}
```
> **ポイント**: Rustのモジュールシステムは、コードの整理とカプセル化を強力にサポートします。どのアイテムを外部に公開し、どれを内部の実装詳細として隠すかをきめ細かく制御できます。

---

## イテレータ (Iterator) (第4章参照)

Rustのイテレータは、コレクションの要素を順次処理するための強力な抽象化であり、**ゼロコスト抽象化**の好例です。遅延評価され、メソッドチェーンをサポートします。

### イテレータの生成方法

コレクションからイテレータを生成する方法は、所有権の扱いにより主に3種類あります。

```rust
let mut v = vec![1, 2, 3];

// 1. `.iter()`: 不変参照のイテレータ (要素は `&T` 型)
//    コレクションを読み取るが、所有権は移動しない
for item in v.iter() {
    println!("Read: {}", item);
}
// `v` はこの後も使える

// 2. `.iter_mut()`: 可変参照のイテレータ (要素は `&mut T` 型)
//    コレクションの要素をその場で変更できる
for item in v.iter_mut() {
    *item *= 2; // 参照をデリファレンスして値を変更
}
// `v` はこの後も使える (要素は変更されている)

// 3. `.into_iter()`: 所有権を消費するイテレータ (要素は `T` 型)
//    コレクション自体の所有権をイテレータにムーブするため、この後コレクションは使えなくなる
for item in v.into_iter() {
    println!("Consume: {}", item);
}
// `v` はこの後使えない (ムーブ済み)
```

### イテレータアダプタ (メソッドチェーン)

イテレータは様々なアダプタメソッドをチェーンして、効率的かつ宣言的にデータを処理できます。

```rust
let numbers = vec![1, 2, 3, 4, 5];

let result: Vec<i32> = numbers.iter() // numbersへの不変参照イテレータを生成
    .filter(|&x| x % 2 == 0)           // 偶数のみフィルタリング (要素は `&i32` なので `&x` でデリファレンス)
    .map(|&x| x * x)                   // 各要素を2乗
    .collect();                        // 結果を新しい `Vec` に収集
// result は `[4, 16]`
```

### よく使うイテレータメソッド

| メソッド | 説明 |
|---|---|
| `.iter()` | コレクションの不変参照イテレータ (`&T`) |
| `.iter_mut()` | コレクションの可変参照イテレータ (`&mut T`) |
| `.into_iter()` | コレクションの所有権を消費するイテレータ (`T`) |
| `.enumerate()` | `(インデックス, 要素)` のペアを生成 |
| `.map(f)` | 各要素に関数 `f` を適用して変換 |
| `.filter(p)` | 条件 `p` に合う要素のみを抽出 |
| `.find(p)` | 条件 `p` に合う最初の要素を `Option<T>` で検索 |
| `.collect()` | イテレータの結果を任意のコレクション型に収集 |
| `.count()` | 残りの要素数をカウント |
| `.sum()` | 数値要素の合計を計算 |
> **ポイント**: イテレータを使うと、高い可読性を保ちながら、コンパイラによる強力な最適化（ゼロコスト抽象化）の恩恵を受けられます。

---

## 属性 (Attributes) とマクロ (Macros)

Rustでは、コンパイラに特別な指示を与えるための「属性」と、コード生成のための「マクロ」という強力なメタプログラミング機能があります。

### 属性 (`#[...]`, `#![...]`)

属性はコードの振る舞いを変更したり、メタデータを付与したりします。

```rust
// `#[derive(...)]`: 指定されたトレイトの実装をコンパイラに自動生成させる (第7章参照)
#[derive(Debug, Clone, PartialEq)]
struct MyStruct {
    data: i32,
}

// `#[inline]`: 関数をインライン化するようコンパイラにヒントを与える (第7章参照)
#[inline]
fn calculate_fast(x: i32) -> i32 {
    x * 2
}

// `#[cfg(...)]`: 特定の条件が満たされた場合にのみコードをコンパイルする (条件付きコンパイル) (第6章参照)
#[cfg(test)] // テストビルド時のみコンパイルされるモジュールや関数
mod test_helpers {
    // ...
}

// `#[test]`: 関数をテスト関数としてマークする
#[test]
fn it_works() {
    assert_eq!(2 + 2, 4);
}
```

### マクロ (`macro!`)

マクロは、コンパイル時にコードを生成する機能です。同じようなパターンが繰り返されるコードを簡潔に書くことができます。

```rust
// `println!`: コンソールに出力するマクロ (format! を内部で使う)
println!("Hello, {}!", "world");

// `format!`: 文字列を整形して新しい String を生成するマクロ
let formatted_string = format!("Value is: {}", 42); // "Value is: 42"

// `vec!`: Vec<T> を簡単に初期化するマクロ
let my_vec = vec![1, 2, 3];

// `panic!`: 回復不能なエラーを発生させ、プログラムを終了させるマクロ (第5章参照)
// panic!("Something went wrong!");

// テストでよく使われるアサーションマクロ
assert!(true);               // 条件がtrueであることを確認
assert_eq!(2 + 2, 4);        // 2つの値が等しいことを確認
assert_ne!(1, 2);            // 2つの値が等しくないことを確認
```
> **ポイント**: 属性やマクロは、コンパイラの動作を制御したり、定型的なコードの記述を簡略化したりすることで、Rustの表現力と効率性を高めます。

---

## `unsafe` (コンパイラとの契約) (第7章参照)

`unsafe` キーワードは、プログラマがRustの安全保証（メモリ安全性、データ競合の回避など）の責任を負うことをコンパイラに宣言するものです。`unsafe` は借用チェッカを無効にするわけではありません。

### `unsafe` ブロック

`unsafe` ブロック内では、Rustのコンパイラが通常禁止する5つの操作が許可されます。

```rust
unsafe {
    // 1. 生ポインタ (`*const T`, `*mut T`) をデリファレンスする
    let x = *raw_ptr;

    // 2. `unsafe` な関数やメソッドを呼び出す（C言語の関数や、一部のRust標準ライブラリ関数）
    some_ffi_function();

    // 3. 境界チェックなしで配列要素にアクセスする (`get_unchecked`)
    let byte = *bytes.get_unchecked(i);

    // 4. 静的可変変数 (`static mut`) にアクセス、変更する
    // STATIC_MUT += 1; // グローバル変数定義が必要

    // 5. `union` のフィールドにアクセスする
}
```

### `unsafe` な関数

`unsafe` な操作を含む関数全体を `unsafe fn` として宣言することもできます。この場合、その関数を呼び出す側が `unsafe` ブロックで囲む必要があります。

```rust
// `unsafe` な関数を宣言
unsafe fn dangerous() {
    // この関数内では `unsafe` な操作が安全であるとプログラマが保証
}

fn call_dangerous() {
    unsafe { // `dangerous()` を呼び出す側が `unsafe` ブロックで囲む必要がある
        dangerous();
    }
}
```
> **ポイント**: `unsafe` は、パフォーマンスがクリティカルな部分やFFIなど、特定の状況で安全な抽象化を構築するために必要なツールです。しかし、その使用には極めて慎重な検討と深い理解が求められます。

---

## FFI (Foreign Function Interface) と Ruby拡張 (第8章参照)

RustはC ABI互換のライブラリ (`cdylib`) を生成できるため、他の言語からRustのコードを呼び出すための強力なツールとなります。
Rubyとの連携では、RubyのC APIを写した低レベルなバインディングの `rb-sys` の上に、安全なAPIを提供する層を重ねて使うのが一般的です。
その層としてよく使われるのは `magnus` クレートです。
LexerKitは、Makiriというプロジェクトから `vendor/nupur` に写した **Nupur** を使っています。

### `rb-sys`: 低レベルなC APIバインディング

`rb-sys` はRubyのC APIの関数宣言をそのままRustに写したクレートです。
呼び出しはどれも `unsafe` で、`VALUE` の型の区別、GCに値を見せること、raise（`longjmp`）がRustのフレームを飛び越えることなどは、呼び出す側がすべて面倒を見なければなりません。
LexerKitの拡張ライブラリは `rb-sys` を直接は使わず、Nupurの中の `nupur_sys` だけが `rb-sys` に依存しています。

### Nupur: LexerKitが使うバインディング層

Nupurでは、Rubyのメソッドは「GVLを持っている証拠のトークン `&Ruby` を受け取り、`Result` を返すRustの関数」として書きます。
`method!` マクロがその関数をRubyから呼べる形（トランポリン）に包み、`Err` をRubyの例外に、panicを拡張ライブラリの内部エラーに変えます。

```rust
// ext/lexer_kit_rust/src/fast_stream.rs より（抜粋）
/// `#eof?`
fn eof(_: &Ruby, this: Value) -> Result<bool, Error> {
    Ok(stream(this)?.data().buffer.borrow().eof())
}

pub(crate) fn init(ruby: &Ruby, lexer_kit: RModule) -> Result<(), Error> {
    let class = lexer_kit.define_data_class(ruby, "LexStream", None)?;
    STREAM_CLASS.set(class)?;
    class.define_method("eof?", method!(eof, 0))?;
    // ...
    Ok(())
}
```

Rustの構造体をRubyのオブジェクトに入れるときは、構造体に `Payload` トレイトを実装し、`TypedType` と `Birth` でオブジェクトを作ります。
構造体自身はRubyの値を持たず、生かしておきたいRubyの値は固定個数のスロットに入れます。
スロットはNupurがGCにマークするので、拡張ライブラリはマーク関数を書きません。

> **ポイント**: `magnus` は引数の自動変換などがあって短く書ける汎用のバインディングです。
> Nupurは扱うC関数を絞り、raise、GVL、GCの規則を型とlint（`rake nupur:lint`）で強制します。
> 両者の比較は [vendor/nupur/README.ja.md](../../vendor/nupur/README.ja.md) の「Magnus との比較」にあります。

---

## 型変換 (Type Conversion)

Rustでは、型安全性を重視するため、他の言語のように暗黙的な型変換はほとんど行われません。明示的な型変換が必要になります。

### `as` キャスト

プリミティブ型（数値型など）の間の変換に最もよく使われます。ただし、変換によって値が失われる可能性があるため注意が必要です。

```rust
let x: i32 = -42;
let y: u64 = x as u64; // -42 が大きな正の数に変換される可能性がある (オーバーフロー)

let z: u8 = 255;
let w: i8 = z as i8;   // 255 (u8) が -1 (i8) に変換される (オーバーフロー)
```
> **警告**: `as` キャストは安全ではない場合があります。特に符号付き/なし整数間の変換や、大きな型から小さな型への変換では、意図しない値になることがあります。

### `From`/`Into` トレイト

`From` トレイトと `Into` トレイトは、型安全な変換を実装するための標準的な方法です。`From<T> for U` が実装されていれば、`U` から `T` への `into()` も自動的に実装されます。

```rust
let s_from: String = String::from("hello"); // From トレイトを使った変換
let s_into: String = "world".into();         // Into トレイトを使った変換 (String::from と同等)
```

### `.parse()` メソッド

文字列から数値型への変換によく使われます。`Result` を返すため、パースの失敗を安全に扱えます。

```rust
let num_res: Result<i32, _> = "42".parse(); // `Result<i32, ParseIntError>` を返す
let num_parsed: i32 = num_res.unwrap();    // パース成功なら 42、失敗ならパニック

// `?` 演算子と組み合わせてエラー伝播
fn get_age(s: &str) -> Result<u8, String> {
    s.parse::<u8>().map_err(|e| format!("年齢のパースに失敗: {}", e))
}
```
> **ポイント**: 可能であれば `as` キャストよりも `From`/`Into` や `.parse()` のように、型システムや `Result` を活用した明示的かつ安全な変換方法を使うべきです。

---

## よく見るパターン (Common Idioms and Patterns)

Rustのコードベースで頻繁に登場する、覚えておくと便利なイディオムやパターンです。

### `if let` (単一パターンのマッチ)

`match` 式は網羅的ですが、特定の1つのパターンにだけ興味があり、他のパターンを無視したい場合に `if let` を使います。

```rust
let some_option: Option<i32> = Some(10);

if let Some(value) = some_option { // `some_option` が `Some(value)` の場合にのみブロックを実行
    println!("`if let` で値 {} を取得しました", value);
}
// `some_option` が `None` の場合、何もしない
```

### `while let` (パターンがマッチする間ループ)

`if let` と同様に、特定のパターンがマッチする間だけループを継続させたい場合に便利です。特にイテレータの要素を消費する際によく使われます。

```rust
let mut stack = vec![1, 2, 3];

while let Some(top) = stack.pop() { // `stack.pop()` が `Some(top)` を返す限りループ
    println!("スタックから {} をポップしました", top);
}
// Output:
// スタックから 3 をポップしました
// スタックから 2 をポップしました
// スタックから 1 をポップしました
```

### `?` 演算子での早期リターン (第5章参照)

`Result` や `Option` を返す関数内で、エラー（または `None`）が発生したら即座にそのエラー（または `None`）を呼び出し元に返すために使われます。

```rust
use std::io::{self, Read};
use std::fs::File;

fn read_username_from_file() -> Result<String, io::Error> {
    let mut f = File::open("hello.txt")?; // エラーならここで `Err` を返して終了
    let mut s = String::new();
    f.read_to_string(&mut s)?;           // エラーならここで `Err` を返して終了
    Ok(s)
}
```

### `match` でのタプルパターン

複数の値を同時にパターンマッチさせたい場合に、タプルと `match` を組み合わせることができます。

```rust
let x = Some(10);
let y: Option<i32> = None;

match (x, y) { // `(x, y)` の両方をパターンマッチ
    (Some(a), Some(b)) => println!("両方Some: {}", a + b),
    (Some(a), None) => println!("xはSome: {}", a),
    (None, Some(b)) => println!("yはSome: {}", b),
    _ => println!("少なくとも一つはNoneです"), // 他の全てのケースをキャッチ
}
```

### 構造体の更新構文 (`..`)

既存の構造体のインスタンスから新しいインスタンスを生成し、一部のフィールドだけを変更したい場合に便利です。

```rust
struct Point3D {
    x: i32,
    y: i32,
    z: i32,
}

let p1 = Point3D { x: 1, y: 2, z: 3 };
// p1のフィールドを再利用し、xだけを10に変更した新しいインスタンスを生成
let p2 = Point3D { x: 10, ..p1 };
// p2 は { x: 10, y: 2, z: 3 }
```
> **ポイント**: これらのパターンを習得することで、Rustのコードをより効率的かつ安全に記述し、他者のコードをスムーズに読み解くことができるようになります。

---

[← 第10章](./10-next-steps.md) | [目次](./README.md)
