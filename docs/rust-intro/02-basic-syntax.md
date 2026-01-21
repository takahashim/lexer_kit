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

### 変数束縛: let

Rustでは変数を「宣言」ではなく「束縛」と呼びます:

```rust
let x = 5;        // xに5を束縛
let name = "Rust"; // nameに文字列を束縛
```

**デフォルトは不変（immutable）**:

```rust
let x = 5;
x = 6;  // ❌ エラー！不変な束縛は変更できない
```

可変にするには `mut` を付けます:

```rust
let mut x = 5;
x = 6;  // ✅ OK、mutが付いているので変更できる
```

> 💡 **他言語との比較**
> - JavaScript: `const` vs `let` に似ている
> - Rust: デフォルトが「const」相当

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

**LexerKitで頻出する型**:

```rust
let token_id: u16 = 8;       // トークンID
let position: usize = 0;     // バッファ位置
let bytes: &[u8] = b"hello"; // バイト列スライス
```

---

## 2.2 関数

### 基本形

```rust
fn add(a: i32, b: i32) -> i32 {
    a + b  // セミコロンなし = 戻り値
}
```

**重要なルール**:
- 引数と戻り値の型は**必ず明示**
- 最後の式（セミコロンなし）が戻り値になる
- `return` は早期リターンにのみ使う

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
    // コンストラクタ（慣例的にnew）
    fn new() -> Self {
        Self { value: 0 }
    }

    // 参照メソッド（読み取りのみ）
    fn get(&self) -> i32 {
        self.value
    }

    // 可変参照メソッド（書き込み可能）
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

**selfの種類**:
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

**タプル構造体**:

```rust
struct Color(u8, u8, u8);  // RGBカラー

let red = Color(255, 0, 0);
println!("R = {}", red.0);
```

### enum（列挙型）

Rustのenumは「代数的データ型」で、各バリアントがデータを持てます:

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

**標準ライブラリの重要なenum**:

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

**matchは網羅的**:

```rust
let opt: Option<i32> = Some(42);

// 全パターンを列挙しないとコンパイルエラー
match opt {
    Some(n) => println!("値: {}", n),
    None => println!("値なし"),
}
```

**if let（単一パターンの場合）**:

```rust
if let Some(n) = opt {
    println!("値: {}", n);
}
// Noneの場合は何もしない
```

---

## 2.4 制御構文

### if式

Rustの `if` は**式**です（値を返す）:

```rust
// 文として使う
if x > 0 {
    println!("正");
}

// 式として使う
let sign = if x > 0 { "正" } else { "負" };
```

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

**break with value**（loopだけの特殊機能）:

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
