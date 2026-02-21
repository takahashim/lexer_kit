# 第2章: 基本文法クイックツアー

[← 第1章](./01-overview.md) | [目次](./README.md) | [第3章 →](./03-ownership.md)

---

## この章で学ぶこと

- 変数と型
- 関数の書き方
- 構造体とenum
- 制御構文

この章を読めば、Rustのコードが「なんとなく読める」ようになります。

---

## 2.1 変数と型

### 変数束縛と不変性

Rustでは `let` を使って変数を定義します。最大の特徴は、**デフォルトで不変（immutable）**であることです。

```rust
let x = 5;
x = 6;  // ❌ エラー！一度束縛した値は変更できない
```

これは、多くの言語で `const` (JavaScript) や `final` (Java/C#) を使って変数を宣言するのに似ています。安全性を重視するRustの思想の現れです。

値を変更したい場合は `mut` (mutable) キーワードを付けます。

```rust
let mut x = 5;
x = 6;  // ✅ OK
```

JavaScriptの `let` は、Rustの `let mut` に近いと考えると分かりやすいでしょう。

### 型注釈

Rustは型推論がありますが、明示することもできます:

```rust
let x = 5;           // 型推論 → i32
let y: i32 = 5;      // 明示的にi32
let z: u64 = 100;    // 明示的にu64
```

### よく使う型

| 型 | 説明 | 例 |
|----|------|-----|
| `i32` | 32ビット符号付き整数 | `-1`, `42` |
| `u32` | 32ビット符号なし整数 | `0`, `100` |
| `usize` | ポインタサイズの符号なし整数 | 配列インデックスに使う |
| `bool` | 真偽値 | `true`, `false` |
| `char` | Unicode文字 | `'a'`, `'あ'` |
| `&str` | 文字列スライス（借用） | `"hello"` |
| `String` | 所有する文字列 | `String::from("hello")` |

---

### `&str`と`String`の違い

`&str`と`String`はどちらも文字列を扱いますが、役割が異なります。これはRustの所有権システムに深く関わっており、第3章で詳しく学びます。

今は、以下のように理解しておくと良いでしょう:
- **`&str` (文字列スライス)**:
  - データの「一部分を参照」する、軽量なビュー。
  - 他の言語の「文字列ポインタ」や「string view」に似ています。
  - サイズ変更はできず、非常に高速。
  - `"hello"`のような文字列リテラルは、実は`&'static str`という特殊な`&str`です。
- **`String`**:
  - データ全体を所有し、変更可能な文字列。
  - Javaの`StringBuilder`やC++の`std::string`のように、ヒープにデータを持ち、追加や変更が可能です。
  - `String::from("hello")`や`"hello".to_string()`で作ります。

#### 使い分けの基本

- 関数が文字列を**受け取るだけ**なら、`&str`を使います。これにより、`String`でも`&str`でも両方受け取れる柔軟な関数になります。
- 関数が文字列を**生成して返す**場合や、**中で変更**する必要がある場合は`String`を使います。

---

#### LexerKitで頻出する型

```rust
let token_id: u16 = 8;       // トークンID
let position: usize = 0;     // バッファ位置
let bytes: &[u8] = b"hello"; // バイト列スライス
```

---

## 2.2 関数

### 関数と式ベースの戻り値

```rust
fn add(a: i32, b: i32) -> i32 {
    a + b  // セミコロンなし。これがこの関数の戻り値になる
}
```

Rustは**式指向言語 (expression-oriented language)** です。これは、多くのコード片が「文 (statement)」ではなく「式 (expression)」として評価され、値を返すことを意味します。
- **式 (expression)**: `a + b` や `if x > 0 { 1 } else { -1 }` のように、評価されて値を返すもの。
- **文 (statement)**: `let x = 5;` のように、値を返さないもの（実際には `()` というユニット値を返す）。

関数の本体も、最後の式がその関数の戻り値となります。そのため、`return` キーワードを省略できるのが一般的です。

#### 重要なルール

- 引数と戻り値の型は**必ず明示**します。
- 関数の最後の式（セミコロンなし）が戻り値になります。
- `return` は、関数途中で値を返したい場合（早期リターン）にのみ使います。

```rust
// 戻り値がない場合
fn greet(name: &str) {
    println!("Hello, {}!", name);
}  // 戻り値型を省略 = ()を返す

// 早期リターン
fn check_positive(x: i32) -> bool {
    if x <= 0 {
        return false;  // 明示的return
    }
    true  // 暗黙の戻り値
}
```

### メソッド

構造体にメソッドを定義するには `impl` ブロックを使います:

```rust
struct Counter {
    value: i32,
}

impl Counter {
    // 関連関数（`self`を取らない）。慣例的にコンストラクタとして使う
    fn new() -> Self {
        Self { value: 0 }
    }

    // `&self` を取るメソッド（不変の借用）
    // 自身のデータを読み取るが、変更はしない
    fn get(&self) -> i32 {
        self.value
    }

    // `&mut self` を取るメソッド（可変の借用）
    // 自身のデータを変更する
    fn increment(&mut self) {
        self.value += 1;
    }
}

// 使い方
let mut counter = Counter::new();
println!("{}", counter.get());  // 0
counter.increment();
println!("{}", counter.get());  // 1
```

#### selfの種類

| パターン | 意味 |
|----------|------|
| `&self` | 自身の不変参照（読み取り専用） |
| `&mut self` | 自身の可変参照（書き込み可能） |
| `self` | 自身の所有権を取る（メソッド後に使えなくなる） |

---

## 2.3 構造体とenum

### 構造体（struct）

```rust
// 定義
struct Point {
    x: i32,
    y: i32,
}

// 生成
let p = Point { x: 10, y: 20 };

// フィールドアクセス
println!("x = {}", p.x);
```

#### タプル構造体

```rust
struct Color(u8, u8, u8);  // RGBカラー

let red = Color(255, 0, 0);
println!("R = {}", red.0);
```

### enum（列挙型）

C言語やJavaのenumとは異なり、Rustのenumは「代数的データ型（Algebraic Data Type）」です。これは、**「型が取りうる複数の状態を定義し、各状態が異なるデータを持つことができる」** という意味です。

これにより、非常に表現力豊かな型を安全に作ることができます。

```rust
// 単純なenum
enum Direction {
    Up,
    Down,
    Left,
    Right,
}

// データを持つenum
enum Message {
    Quit,                       // データなし
    Move { x: i32, y: i32 },    // 構造体風
    Write(String),              // タプル風
    ChangeColor(u8, u8, u8),    // 複数の値
}
```

#### 標準ライブラリの重要なenum

```rust
// 値があるかないか
enum Option<T> {
    Some(T),  // 値あり
    None,     // 値なし
}

// 成功か失敗か
enum Result<T, E> {
    Ok(T),   // 成功
    Err(E),  // 失敗
}
```

#### `null`や例外の代わりに

他の多くの言語は、値が存在しないことを `null` や `nil` で表現し、エラー処理に例外 (exceptions) を使います。
- `null` は「ぬるぽ」で有名なNullPointerExceptionなど、実行時エラーの温床です。
- 例外は、どこで発生してどこで補足されるのか、コードを追わないと分かりにくいことがあります。

Rustはこれらの問題を解決するために `Option` と `Result` を使います。
- **`Option<T>`**: 「値がない」という状態を型システムに組み込みます。値を使う前に `Some` なのか `None` なのかを**コンパイル時にチェック強制**させることで、`null`参照による実行時エラーを根絶します。
- **`Result<T, E>`**: 「失敗する可能性がある」ことを関数の戻り値型で明示します。これにより、エラー処理を忘れるというミスを防ぎます。

この2つのenumは、Rustの安全性と信頼性を支える非常に重要な柱です。

### パターンマッチ（match）

```rust
let direction = Direction::Up;

match direction {
    Direction::Up => println!("上"),
    Direction::Down => println!("下"),
    Direction::Left => println!("左"),
    Direction::Right => println!("右"),
}
```

#### matchは網羅的

```rust
let opt: Option<i32> = Some(42);

// 全パターンを列挙しないとコンパイルエラー
match opt {
    Some(n) => println!("値: {}", n),
    None => println!("値なし"),
}
```

#### if let（単一パターンの場合）

```rust
if let Some(n) = opt {
    println!("値: {}", n);
}
// Noneの場合は何もしない
```

---

## 2.4 制御構文

### if式

Rustの `if` は文ではなく**式**なので、値を返すことができます。これは三項演算子 (`condition ? a : b`) がない理由でもあります。

```rust
let x = 5;

// ifを文として使う（値を返さない）
if x > 0 {
    println!("xは正です");
}

// ifを式として使う（値を返す）
let sign = if x > 0 { "正" } else { "負" }; // signは"正"になる

// `if` の各ブロックは同じ型を返す必要がある
// let value = if x > 0 { 5 } else { "hello" }; // ❌ エラー！
```

`if` が値を返せるのは、先ほど説明した「式指向言語」という特徴の現れの一つです。

### ループ

```rust
// 無限ループ
loop {
    // ...
    if condition {
        break;  // 脱出
    }
}

// whileループ
while x < 10 {
    x += 1;
}

// forループ（イテレータ）
for i in 0..10 {
    println!("{}", i);  // 0から9
}

// コレクションのイテレーション
for item in &vec {
    println!("{}", item);
}
```

#### break with value（loopだけの特殊機能）

```rust
let result = loop {
    if condition {
        break 42;  // ループから値を返す
    }
};
```

---

## 2.5 LexerKitのコード例

これまで学んだ構文を使って、LexerKitの実際のコードを見てみましょう:

```rust
// types.rsより
pub struct Instruction {
    pub opcode: u8,
    pub arg_hi: u8,
    pub arg_mid: u8,
    pub arg_lo: u8,
}

impl Instruction {
    // 24ビット引数を取得
    pub fn arg(&self) -> u32 {
        ((self.arg_hi as u32) << 16)
            | ((self.arg_mid as u32) << 8)
            | (self.arg_lo as u32)
    }
}
```

読み解き:
- `pub` は公開（他のモジュールから使える）
- `&self` で自身を借用
- ビット演算でu8×3をu32に合成
- 最後の式が戻り値

```rust
// vm.rsより
pub enum StepResult {
    Emit(EmitResult),  // トークン発行
    Halt,              // 終了
}

pub fn step(vm: &mut VmState) -> StepResult {
    while (vm.ip as usize) < vm.prog.instructions.len() {
        let instr = &vm.prog.instructions[vm.ip as usize];
        let opcode = instr.opcode;

        if opcode == OP_HALT {
            return StepResult::Halt;
        }

        // ... オペコード実行
    }
    StepResult::Halt
}
```

読み解き:
- `&mut VmState` でVM状態を可変借用
- `while` ループで命令を実行
- `match` や早期 `return` で制御

---

## 2.6 この章のまとめ

✅ **変数**
- `let` で束縛、デフォルト不変
- `let mut` で可変
- 型推論があるが明示も可能

✅ **関数**
- `fn name(args) -> ReturnType { ... }`
- 最後の式（セミコロンなし）が戻り値
- `&self`, `&mut self` でメソッド定義

✅ **構造体とenum**
- `struct` でデータをまとめる
- `enum` で複数の状態を表現
- `match` でパターンマッチ

✅ **制御構文**
- `if` は式（値を返せる）
- `loop`, `while`, `for` でループ
- `break`, `return` で脱出

---

## 確認問題

1. 次のコードのエラーを修正してください:
   ```rust
   let x = 5;
   x = 10;
   ```

2. 次の関数を完成させてください:
   ```rust
   fn max(a: i32, b: i32) -> i32 {
       // aとbのうち大きい方を返す
   }
   ```

3. 次のenumに対して、すべてのパターンを処理するmatch式を書いてください:
   ```rust
   enum Status { Success, Error(String) }
   ```

<details>
<summary>回答を見る</summary>

1. **`mut` を追加する**:
   ```rust
   let mut x = 5;
   x = 10;
   ```

2. **if式を使う**:
   ```rust
   fn max(a: i32, b: i32) -> i32 {
       if a > b { a } else { b }
   }
   ```

3. **matchで網羅**:
   ```rust
   match status {
       Status::Success => println!("成功"),
       Status::Error(msg) => println!("エラー: {}", msg),
   }
   ```

</details>

---

[← 第1章](./01-overview.md) | [目次](./README.md) | [第3章: 所有権と借用（最重要） →](./03-ownership.md)
