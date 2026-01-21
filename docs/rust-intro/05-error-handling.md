# 第5章: エラー処理

[← 第4章](./04-collections.md) | [目次](./README.md) | [第6章 →](./06-modules.md)

---

## この章で学ぶこと

- Option: 値がないかもしれない
- Result: 失敗するかもしれない
- `?` 演算子でエラー伝播
- パニック vs 回復可能なエラー

---

## 5.1 回復可能なエラー①: `Option<T>` で「値がない」可能性を表現する

多くの言語では、値が存在しないことを `null` や `nil` で表現します。しかし、`null` は「百万ドルの間違い」とも呼ばれ、NullPointerExceptionのような実行時エラーの最大の原因です。

Rustは `null` を持ちません。その代わりに、**`Option<T>`** enumを使って「値が存在しない可能性」を型システムに組み込みます。

```rust
enum Option<T> {
    Some(T), // 値が存在する場合
    None,    // 値が存在しない場合
}
```

関数が `Option<String>` を返す場合、コンパイラは呼び出し元に `Some` と `None` の両方のケースを処理するように強制します。これにより、**`null` チェック忘れによるバグをコンパイル時に完全に防ぎます**。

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

### `Option<T>` の値の取り出し方

`Option` から値を取り出すには、いくつかの方法があります。

#### 1. パターンマッチ (`match` / `if let`)
最も安全で基本的な方法です。
```rust
let opt: Option<&str> = Some("hello");
match opt {
    Some(s) => println!("Got a string: {}", s),
    None => println!("Got nothing"),
}
```

#### 2. `.unwrap()` メソッド（注意が必要！）
`Some(T)` から `T` を取り出しますが、`None` だった場合は**パニック**します。
```rust
let value = Some(42).unwrap(); // 42
// let value = None.unwrap();    // ❌ パニック！
```
> **警告**: `.unwrap()` は、テストコードや「ここで`None`になることはプログラムのバグだ」と確信できる場合を除き、安易に使うべきではありません。パニックは回復不能なエラーだからです。

#### 3. デフォルト値付きのメソッド
`None` の場合に安全なデフォルト値を提供します。
```rust
// .unwrap_or(default): Noneの場合に指定したデフォルト値を返す
let value = Some(42).unwrap_or(0); // 42
let value = None.unwrap_or(0);     // 0

// .unwrap_or_else(f): Noneの場合にクロージャを実行してデフォルト値を生成
let value = None.unwrap_or_else(|| {
    // 何か重い計算など
    1 + 1
}); // 2
```
#### 4. `map` で変換
`Some` の場合だけ中の値を変換し、`None` は `None` のままにします。
```rust
let len: Option<usize> = Some("hello").map(|s| s.len()); // Some(5)
let len: Option<usize> = None.map(|s| s.len());           // None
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

## 5.2 回復可能なエラー②: `Result<T, E>` で失敗を表現する

`Option` が「値の有無」を表現したのに対し、`Result` は「**操作が成功したか、失敗したか**」を表現します。他の多くの言語が `try-catch` 例外を使う場面で、Rustは `Result` を使います。

```rust
enum Result<T, E> {
    Ok(T),   // 成功。Tは成功した値の型
    Err(E),  // 失敗。Eはエラーの型
}
```

### なぜ例外より `Result` なのか？

JavaやRubyの例外（特に非チェック例外）は、どの関数が例外を投げる可能性があるのか、シグネチャを見ただけでは分かりません。これにより、エラー処理のし忘れが発生しがちです。

一方、関数が `Result<i32, io::Error>` を返す場合、「成功すれば `i32` を、失敗すれば `io::Error` を返す」ということが**型レベルで保証**されます。これにより、コンパイラがエラー処理を強制してくれるため、より堅牢なプログラムを書くことができます。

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

### `Result<T, E>` の値の取り出し方

`Result` の扱い方は `Option` にとてもよく似ています。

#### 1. パターンマッチ (`match` / `if let`)
最も安全な方法です。
```rust
let result: Result<i32, &str> = Ok(100);
match result {
    Ok(value) => println!("Success: {}", value),
    Err(error) => println!("Error: {}", error),
}
```

#### 2. `.unwrap()` と `.expect()`（注意が必要！）
`.unwrap()` は `Ok(T)` から `T` を取り出しますが、`Err(E)` だった場合は**パニック**します。`.expect(msg)` はパニック時のカスタムメッセージを指定できる点以外は `unwrap` と同じです。
```rust
let value = Ok(42).unwrap(); // 42
// let value = Err("oops").unwrap();    // ❌ パニック！
let value = Err("oops").expect("Something went wrong"); // ❌ パニック！(メッセージ付き)
```
> **警告**: `Option` と同様、これらのメソッドはテストやプロトタイプ以外での使用は慎重になるべきです。

#### 3. デフォルト値付きのメソッド
`Err` の場合に安全なデフォルト値を提供します。
```rust
// .unwrap_or(default): Errの場合に指定したデフォルト値を返す
let value = Ok(42).unwrap_or(0); // 42
let value = Err("oops").unwrap_or(0);     // 0
```
#### 4. `map` 系メソッド
`Ok` の値や `Err` の値を変換します。
```rust
// map: Okの値を変換
let res: Result<i32, &str> = Ok(5);
let mapped = res.map(|x| x * 2); // Ok(10)

// map_err: Errの値を変換
let res: Result<i32, &str> = Err("oops");
let mapped = res.map_err(|e| format!("Error was: {}", e)); // Err("Error was: oops")
```

---

## 5.3 エラーの伝播: `?` 演算子

多くの関数では、エラーをその場で処理せず、呼び出し元にそのまま返したい（伝播させたい）場合がほとんどです。`match` を毎回書くのは冗長です。

```rust
use std::fs::File;
use std::io::{self, Read};

// `match` を使ったエラー伝播
fn read_file_verbose() -> Result<String, io::Error> {
    let mut f = match File::open("hello.txt") {
        Ok(file) => file,
        Err(e) => return Err(e), // エラーをそのまま返す
    };
    // ...
    Ok(String::new())
}
```

この「`Ok` なら値を取り出し、`Err` なら即座に `return Err` する」という定型句を、たった1文字で実現するのが **`?` 演算子** です。

### `?` の使い方 (`Result`)

`Result` を返す式の後ろに `?` を付けるだけです。

```rust
// `?` を使った同じ処理
fn read_username() -> Result<String, io::Error> {
    let mut s = String::new();

    // `File::open` が `Err` を返したら、この関数も `Err` を返して終了
    // `Ok` なら、中の `File` を `f` に束縛
    let mut f = File::open("username.txt")?;

    // `f.read_to_string` が `Err` を返したら、この関数も `Err` を返して終了
    f.read_to_string(&mut s)?;

    Ok(s)
}
```
`?` 演算子のおかげで、成功時の処理（ハッピーパス）に集中してコードを読むことができ、可読性が劇的に向上します。

### `?` は `Option` にも使える

`?` は `Result` だけでなく `Option` にも使えます。`Option` に対して使うと、`Some(v)` なら `v` を返し、`None` なら `None` を返して関数を終了します。

```rust
fn get_first_char(s: &str) -> Option<char> {
    s.chars().next()
}

// 最初の文字の最初のバイトを返す（かもしれない）関数
fn get_first_byte_of_first_char(text: &str) -> Option<u8> {
    let first_char = get_first_char(text)?; // `None` ならここで `None` を返す
    Some(first_char as u8) // 実際にはutf8のエンコーディングが必要
}
```
**注意**: `?` 演算子は、戻り値の型が `Result` または `Option` である関数内でしか使えません（エラー/Noneの型が合う必要があるため）。

---

## 5.4 回復不能なエラー: `panic!`

これまで見てきた `Option` と `Result` は、発生することが予測され、プログラムで対処すべき「**回復可能なエラー**」を扱いました。

一方で、プログラムが継続できないほど深刻な状態に陥ることがあります。例えば、プログラムのバグ（配列の範囲外アクセスなど）がそれに当たります。このような「**回復不能なエラー**」が発生した場合、Rustは**パニック (panic)** します。

パニックが発生すると、現在のスレッドは処理を停止し、スタックを巻き戻し（unwinding）、通常はプログラムが終了します。

### パニックはいつ起きるか？

1.  **`.unwrap()` や `.expect()` の失敗**
    - `None` に対して `.unwrap()` を呼ぶ
    - `Err` に対して `.unwrap()` を呼ぶ
2.  **配列の範囲外アクセス**
    - `let v = vec![1]; let x = v[10];`
3.  **`panic!` マクロによる明示的な呼び出し**
    - `panic!("this is a bug!");`

### `panic!` vs `Result`: 使い分けの哲学

`panic!` と `Result` の使い分けは、エラーの性質によります。

> **原則: そのエラーが発生することが、呼び出し元のコードのバグを示すなら `panic!`。そうでなければ `Result`。**

| シチュエーション | 使うべきは？ | 理由 |
|---|---|---|
| ユーザーが無効な値を入力した | `Result` | 予測可能なエラーであり、プログラムは正常に継続すべき。 |
| 設定ファイルが見つからない | `Result` | よくある事象。デフォルト値で起動するか、エラーメッセージを出して終了すべき。 |
| 内部の計算結果が不整合 | `panic!` | プログラムのロジックにバグがある証拠。安全に継続できない可能性がある。 |
| **ライブラリ**が外部からの不正な引数を受け取った | `panic!` | ライブラリの利用規約（APIコントラクト）違反であり、呼び出し側のバグ。 |
| **アプリケーション**が外部からの不正な引数を受け取った | `Result` | アプリケーションの境界では、あらゆる不正な入力をエラーとして扱うべき。 |


例えば、`Vec` の `[]` アクセスはパニックしますが、これは「範囲外アクセスは常に呼び出し側のバグである」という設計思想に基づいています。もし範囲外アクセスが予測されるなら、`.get()` を使って `Option` として扱うべきです。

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
