# 第3章: 所有権と借用（最重要）

[← 第2章](./02-basic-syntax.md) | [目次](./README.md) | [第4章 →](./04-collections.md)

---

## この章で学ぶこと

- 所有権とは何か
- ムーブとコピー
- 借用（`&` と `&mut`）
- ライフタイムの直感的理解

**⚠️ この章は最重要です。** Rustを理解する鍵は所有権にあります。

---

## 3.1 所有権とは

### すべての値には「所有者」がいる

Rustでは、メモリ上のすべての値に「所有者」となる変数が1つだけ存在します:

```rust
let s = String::from("hello");
//  ↑ sがこのStringの所有者
```

所有者がスコープを抜けると、値は自動的に解放されます:

```rust
{
    let s = String::from("hello");  // sがhelloを所有
    // sを使った処理
}  // ← ここでsがスコープを抜ける → helloは自動的に解放される
```

これにより、**明示的なfreeやdeleteが不要**になります。

### 所有権の3つのルール

1. Rustの各値には「所有者」と呼ばれる変数がある
2. 所有者は常に1つだけ
3. 所有者がスコープを抜けると、値は破棄される

---

## 3.2 ムーブ（移動）

所有権は「移動」します:

```rust
let s1 = String::from("hello");
let s2 = s1;  // ← s1の所有権がs2に移動

println!("{}", s1);  // ❌ エラー！s1はもう使えない
println!("{}", s2);  // ✅ OK
```

**なぜこうなる？**

C言語では、これは「浅いコピー」になり、両方のポインタが同じメモリを指します。解放時にdouble freeが発生します。

```
s1 ──┐
      ├──→ [h][e][l][l][o]  ← double free!
s2 ──┘
```

Rustでは、`s2 = s1` で所有権が移動し、s1は無効になります:

```
s1 ──×  (無効)

s2 ──────→ [h][e][l][l][o]
```

---

## 3.3 コピー（Copy トレイト）

一部の型は所有権が移動せず、「コピー」されます:

```rust
let x = 42;
let y = x;  // ← コピーされる

println!("{}", x);  // ✅ OK、xはまだ使える
println!("{}", y);  // ✅ OK
```

**Copyできる型**:
- 整数型: `i32`, `u64`, `usize` など
- 浮動小数点型: `f32`, `f64`
- 真偽値: `bool`
- 文字型: `char`
- これらだけで構成されるタプルや配列

**Copyできない型（ムーブされる）**:
- `String`
- `Vec<T>`
- `Box<T>`
- その他ヒープを使う型

> 💡 **直感的な理解**
>
> スタックに収まる固定サイズの型（数値など）は高速にコピーできるのでCopy。
> ヒープを使う可変サイズの型（String, Vecなど）は所有権移動が適切。

---

## 3.4 借用（参照）

所有権を移動せずに「借りる」ことができます:

### 不変借用: `&T`

```rust
fn print_length(s: &String) {
    println!("長さ: {}", s.len());
}  // sは借用なので、ここで解放されない

fn main() {
    let s = String::from("hello");
    print_length(&s);  // sを借用として渡す
    println!("{}", s);  // ✅ sはまだ使える
}
```

`&s` は「sへの参照」を作り、所有権は移動しません。

### 可変借用: `&mut T`

読み取りだけでなく、書き込みもしたい場合:

```rust
fn append_world(s: &mut String) {
    s.push_str(", world!");
}

fn main() {
    let mut s = String::from("hello");
    append_world(&mut s);  // 可変借用
    println!("{}", s);  // "hello, world!"
}
```

### 借用の重要なルール

```
┌─────────────────────────────────────────────────────────┐
│  不変借用 (&T) はいくつでも同時に存在できる             │
│  可変借用 (&mut T) は1つだけ存在できる                  │
│  不変借用と可変借用は同時に存在できない                 │
└─────────────────────────────────────────────────────────┘
```

```rust
let mut s = String::from("hello");

// ✅ OK: 不変借用は複数OK
let r1 = &s;
let r2 = &s;
println!("{}, {}", r1, r2);

// ✅ OK: 可変借用は1つだけ
let r3 = &mut s;
r3.push_str("!");

// ❌ エラー: 不変と可変は同時に存在できない
let r1 = &s;
let r2 = &mut s;  // エラー！r1がまだ使われているかもしれない
println!("{}", r1);
```

**なぜこのルール？**

```rust
let mut v = vec![1, 2, 3];
let first = &v[0];   // 不変借用
v.push(4);           // ❌ pushはvを可変借用する
println!("{}", first);  // firstは無効になっている可能性がある
```

`v.push(4)` でベクターが再割り当てされると、`first` が指すアドレスは無効になります。Rustはこれをコンパイル時に検出します。

---

## 3.5 ライフタイム

借用には「寿命」があります。コンパイラが自動的に追跡しますが、明示が必要な場合もあります。

### 基本的な例

```rust
fn main() {
    let r;                      // ─┐ rのライフタイム開始
    {                           //  │
        let x = 5;              // ─┼─┐ xのライフタイム開始
        r = &x;                 //  │ │ rはxへの参照
    }                           //  │ └─ xのライフタイム終了
    // println!("{}", r);       //  │ ❌ rは無効な参照を持つ
}                               // ─┘ rのライフタイム終了
```

### ライフタイム注釈

関数が参照を返す場合、ライフタイムを明示する必要があります:

```rust
// どちらか長い方の文字列を返す
fn longest<'a>(x: &'a str, y: &'a str) -> &'a str {
    if x.len() > y.len() { x } else { y }
}
```

**読み方**:
- `'a` は「ライフタイムa」と読む
- `&'a str` は「ライフタイムaの間有効な文字列参照」
- 戻り値のライフタイムは引数のライフタイムに依存

**使い方**:

```rust
fn main() {
    let s1 = String::from("hello");
    let result;
    {
        let s2 = String::from("world!");
        result = longest(&s1, &s2);
        println!("{}", result);  // ✅ OK、s2はまだ有効
    }
    // println!("{}", result);  // ❌ s2が先に終了するため使えない
}
```

---

## 3.6 LexerKitでの所有権パターン

### VmState のライフタイム

```rust
pub struct VmState<'a> {
    pub prog: &'a CompiledProgram,  // プログラムへの参照
    pub bytes: &'a [u8],            // 入力バイト列への参照
    pub pos: usize,                 // 現在位置（所有）
    // ...
}
```

読み解き:
- `'a` はVmStateが有効な間、`prog`と`bytes`も有効でなければならない
- `pos` はライフタイム注釈がない（VmState自体が所有）

### 関数での借用

```rust
pub fn step(vm: &mut VmState) -> StepResult {
    // vmを可変借用で受け取る
    // この関数内でvm.posなどを変更できる
    vm.pos += 1;
    // ...
}
```

```rust
pub fn collect_tokens(
    prog: &CompiledProgram,  // 不変借用
    bytes: &[u8],            // 不変借用
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    let mut vm = VmState::new(prog, bytes);
    // vmがprogとbytesの参照を保持
    // この関数が終わるまでprogとbytesは有効でなければならない
    // ...
}
```

### 所有権とパフォーマンス

```rust
// ❌ 悪い例: 毎回Stringをコピー
fn process_bad(s: String) -> String {
    // sの所有権を取る = 呼び出し元でsが使えなくなる
    s
}

// ✅ 良い例: 参照で受け取る
fn process_good(s: &str) -> usize {
    s.len()  // 借用するだけなので、コピーは発生しない
}
```

LexerKitでは、入力バイト列を `&[u8]` で受け取り、コピーなしで処理します:

```rust
let bytes = input.as_bytes();  // &[u8]
let tokens = collect_tokens(&prog, bytes)?;  // bytesはコピーされない
```

---

## 3.7 よくあるエラーと対処法

### エラー1: "value borrowed here after move"

```rust
let s = String::from("hello");
let t = s;  // ムーブ
println!("{}", s);  // ❌ エラー
```

**対処法**: クローンするか、参照を使う

```rust
// 方法1: clone
let t = s.clone();

// 方法2: 参照
let t = &s;
```

### エラー2: "cannot borrow as mutable"

```rust
let v = vec![1, 2, 3];
v.push(4);  // ❌ vはmutでない
```

**対処法**: `mut` を付ける

```rust
let mut v = vec![1, 2, 3];
v.push(4);  // ✅
```

### エラー3: "cannot borrow as mutable because it is also borrowed as immutable"

```rust
let mut v = vec![1, 2, 3];
let first = &v[0];
v.push(4);  // ❌ firstがまだ有効
println!("{}", first);
```

**対処法**: 借用の範囲を分離する

```rust
let mut v = vec![1, 2, 3];
{
    let first = &v[0];
    println!("{}", first);  // firstをここで使い終える
}
v.push(4);  // ✅ firstのスコープは終了
```

---

## 3.8 この章のまとめ

✅ **所有権**
- すべての値には所有者が1つだけ
- 所有者がスコープを抜けると値は解放される
- 代入で所有権が移動（ムーブ）する

✅ **コピーとムーブ**
- 数値型などはCopyされる（両方使える）
- String, Vecなどはムーブする（元の変数は無効）

✅ **借用**
- `&T`: 不変借用（複数OK）
- `&mut T`: 可変借用（1つだけ）
- 不変と可変は同時に存在できない

✅ **ライフタイム**
- 参照が有効な期間を表す
- `'a` で明示する場合がある
- コンパイラが安全性を検証

---

## 確認問題

1. 次のコードはなぜエラーになりますか？
   ```rust
   let s1 = String::from("hello");
   let s2 = s1;
   println!("{}", s1);
   ```

2. 次のコードを借用を使って修正してください:
   ```rust
   fn print_twice(s: String) {
       println!("{}", s);
       println!("{}", s);
   }

   let s = String::from("hello");
   print_twice(s);
   print_twice(s);  // ❌ sはもう使えない
   ```

3. 次のコードはなぜコンパイルできますか？
   ```rust
   let x = 42;
   let y = x;
   println!("{} {}", x, y);
   ```

<details>
<summary>回答を見る</summary>

1. **所有権がムーブされたから**。`s2 = s1` で所有権がs2に移動し、s1は無効になります。

2. **参照を使う**:
   ```rust
   fn print_twice(s: &String) {  // または &str
       println!("{}", s);
       println!("{}", s);
   }

   let s = String::from("hello");
   print_twice(&s);  // 借用
   print_twice(&s);  // ✅ sはまだ使える
   ```

3. **i32はCopyトレイトを実装しているから**。`y = x` でxの値がコピーされ、両方が使えます。

</details>

---

[← 第2章](./02-basic-syntax.md) | [目次](./README.md) | [第4章: 標準コレクション →](./04-collections.md)
