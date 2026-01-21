# 第5章: エラー処理

[← 第4章](./04-collections.md) | [目次](./README.md) | [第6章 →](./06-modules.md)

---

## この章で学ぶこと

- Option: 値がないかもしれない
- Result: 失敗するかもしれない
- `?` 演算子でエラー伝播
- パニック vs 回復可能なエラー

---

## 5.1 Option: 値があるかないか

### 基本

`Option<T>` は値が存在するかどうかを表します:

```rust
enum Option<T> {
    Some(T),  // 値あり
    None,     // 値なし
}
```

**他言語との比較**:
- Ruby: `nil` または値
- Python: `None` または値
- Rust: `Option<T>` で明示

```rust
fn find_user(id: u32) -> Option<String> {
    if id == 1 {
        Some(String::from("Alice"))
    } else {
        None
    }
}

let user = find_user(1);  // Some("Alice")
let user = find_user(99); // None
```

### Optionの使い方

```rust
let opt: Option<i32> = Some(42);

// match で処理
match opt {
    Some(n) => println!("値は {}", n),
    None => println!("値なし"),
}

// if let で単一パターン
if let Some(n) = opt {
    println!("値は {}", n);
}

// メソッドで処理
let value = opt.unwrap();         // Some→値、None→パニック
let value = opt.unwrap_or(0);     // Some→値、None→デフォルト
let value = opt.unwrap_or_else(|| compute_default());

// map で変換
let doubled: Option<i32> = opt.map(|n| n * 2);
```

### LexerKitでの使用例

```rust
impl<'a> VmState<'a> {
    // 現在のバイトを取得（EOFならNone）
    pub fn current_byte(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }
}

// 使用側
if let Some(byte) = vm.current_byte() {
    process_byte(byte);
} else {
    // EOF
}
```

---

## 5.2 Result: 成功か失敗か

### 基本

`Result<T, E>` は処理が成功したか失敗したかを表します:

```rust
enum Result<T, E> {
    Ok(T),   // 成功
    Err(E),  // 失敗
}
```

```rust
fn parse_number(s: &str) -> Result<i32, String> {
    match s.parse::<i32>() {
        Ok(n) => Ok(n),
        Err(_) => Err(format!("'{}' は数値ではありません", s)),
    }
}

let result = parse_number("42");   // Ok(42)
let result = parse_number("abc");  // Err("'abc' は数値ではありません")
```

### Resultの使い方

```rust
let result: Result<i32, String> = Ok(42);

// match で処理
match result {
    Ok(n) => println!("成功: {}", n),
    Err(e) => println!("失敗: {}", e),
}

// if let で成功時のみ処理
if let Ok(n) = result {
    println!("成功: {}", n);
}

// メソッドで処理
let value = result.unwrap();       // Ok→値、Err→パニック
let value = result.unwrap_or(0);   // Ok→値、Err→デフォルト
let value = result.ok();           // Result→Option（Errを捨てる）

// map で成功値を変換
let doubled: Result<i32, String> = result.map(|n| n * 2);

// map_err でエラーを変換
let result2: Result<i32, i32> = result.map_err(|_| -1);
```

---

## 5.3 `?` 演算子

`?` は「エラーなら早期リターン」を簡潔に書くための演算子です。

### 基本

```rust
// ?を使わない場合
fn read_file(path: &str) -> Result<String, io::Error> {
    let file = match File::open(path) {
        Ok(f) => f,
        Err(e) => return Err(e),
    };
    // ...
}

// ?を使う場合（同じ意味）
fn read_file(path: &str) -> Result<String, io::Error> {
    let file = File::open(path)?;  // エラーなら即座にreturn Err(e)
    // ...
}
```

### チェーン

```rust
fn read_username() -> Result<String, io::Error> {
    let mut s = String::new();
    File::open("username.txt")?.read_to_string(&mut s)?;
    Ok(s)
}
```

`?` は以下を行います:
1. `Ok(v)` なら `v` を取り出して続行
2. `Err(e)` なら `Err(e)` を返して関数を終了

### LexerKitでの使用例

```rust
// lib.rsより
fn load_from_ruby(rb_data: RHash) -> Result<Self, Error> {
    let prog = deserializer::parse_ruby_data(rb_data)?;  // エラーなら即座にreturn
    Ok(Self {
        prog: RefCell::new(prog),
    })
}

// vm.rsより
pub fn collect_tokens(
    prog: &CompiledProgram,
    bytes: &[u8],
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    // ...
    if let Some(err) = vm.error {
        return Err(err);  // 明示的なreturn Err
    }
    Ok(tokens)
}
```

---

## 5.4 パニック

### パニックとは

回復不能なエラーでプログラムを停止させます:

```rust
// 明示的なパニック
panic!("Something went terribly wrong!");

// インデックス範囲外
let v = vec![1, 2, 3];
let x = v[10];  // panic!

// unwrapの失敗
let opt: Option<i32> = None;
let x = opt.unwrap();  // panic!
```

### パニック vs Result

```rust
// ❌ パニック: ユーザー入力など回復可能な場合には不適切
fn divide(a: i32, b: i32) -> i32 {
    if b == 0 {
        panic!("Division by zero!");
    }
    a / b
}

// ✅ Result: 呼び出し側で対処可能
fn divide(a: i32, b: i32) -> Result<i32, &'static str> {
    if b == 0 {
        Err("Division by zero")
    } else {
        Ok(a / b)
    }
}
```

**使い分け**:
| シチュエーション | 使うもの |
|-----------------|---------|
| プログラムのバグ（到達しないはずのコード） | `panic!` |
| ユーザー入力のエラー | `Result` |
| ファイルが見つからない | `Result` |
| ネットワークエラー | `Result` |
| 配列の範囲外（バグの証拠） | パニック（自動） |

### LexerKitでのパニック使用

```rust
// 無限ループ防止（到達 = バグ）
if step_count > MAX_STEPS_PER_TOKEN {
    return StepResult::Halt;  // パニックではなくHaltを返す
}

// 内部エラー（Result経由で伝える）
if let Some(err) = vm.error {
    return Err(err);
}
```

---

## 5.5 エラー処理のパターン

### パターン1: 即座に処理

```rust
match some_operation() {
    Ok(value) => {
        // 成功時の処理
    }
    Err(e) => {
        println!("エラー: {}", e);
        // エラー時の処理
    }
}
```

### パターン2: エラーを伝播

```rust
fn caller() -> Result<(), Error> {
    let value = some_operation()?;  // エラーなら即座に返す
    another_operation(value)?;
    Ok(())
}
```

### パターン3: デフォルト値

```rust
let value = some_operation().unwrap_or(default_value);
let value = some_operation().unwrap_or_else(|| compute_default());
```

### パターン4: エラーを無視

```rust
// 意図的に無視する場合は明示
let _ = some_operation();

// または ok() でOptionに変換
if let Some(value) = some_operation().ok() {
    // 成功時のみ処理
}
```

---

## 5.6 この章のまとめ

✅ **Option**
- `Some(T)` または `None`
- 値が存在しないかもしれない場合に使う
- `.unwrap()`, `.unwrap_or()`, `.map()` で処理

✅ **Result**
- `Ok(T)` または `Err(E)`
- 失敗する可能性がある操作に使う
- `.unwrap()`, `.map()`, `.map_err()` で処理

✅ **`?` 演算子**
- `Err` なら即座に `return Err(...)`
- エラー伝播を簡潔に書ける
- 戻り値が `Result` の関数内で使用

✅ **パニック**
- 回復不能なエラー
- バグの証拠となる状況で使う
- ユーザー入力には使わない

---

## 確認問題

1. `Option<i32>` の値が `None` の場合に `0` を返すコードを書いてください。

2. 次のコードを `?` を使って書き換えてください:
   ```rust
   fn process() -> Result<i32, String> {
       let x = match parse("42") {
           Ok(v) => v,
           Err(e) => return Err(e),
       };
       Ok(x * 2)
   }
   ```

3. パニックを使うべき場面と Result を使うべき場面をそれぞれ1つ挙げてください。

<details>
<summary>回答を見る</summary>

1. **`unwrap_or` を使う**:
   ```rust
   let value = opt.unwrap_or(0);
   ```

2. **`?` で書き換え**:
   ```rust
   fn process() -> Result<i32, String> {
       let x = parse("42")?;
       Ok(x * 2)
   }
   ```

3.
   - **パニック**: プログラム内部の不変条件が破られた場合（例: 到達しないはずの `unreachable!()` に到達）
   - **Result**: ユーザー入力のバリデーションエラー、ファイルが存在しない場合など

</details>

---

[← 第4章](./04-collections.md) | [目次](./README.md) | [第6章: モジュールとファイル構成 →](./06-modules.md)
