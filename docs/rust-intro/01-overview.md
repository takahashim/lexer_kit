# 第1章: Rustの全体像

[← 目次](./README.md) | [第2章 →](./02-basic-syntax.md)

---

## この章で学ぶこと

- Rustがどんな言語か
- なぜLexerKitでRustを使うのか
- 他の言語との違い

---

## 1.1 Rustとは何か

Rustは「安全で高速なシステムプログラミング言語」です。

2010年にMozillaで開発が始まり、現在ではLinuxカーネル、Android、Windows、Chrome、AWSなど、多くの重要なプロジェクトで採用されています。

### Rustの3つの特徴

- **1. メモリ安全**: GCなしで安全、コンパイル時にバグを検出
- **2. ゼロコスト抽象化**: 高レベルなコードを高速に実行
- **3. 優れたFFI**: C言語や他言語とスムーズに連携

#### 1. メモリ安全

Rustは、C/C++では実行時に発生しうるバグをコンパイル時に検出することで、メモリ安全性を保証します。
これを実現するのが「所有権」と「借用」という独自のシステムです。

例えば、以下はC/C++では実行時バグに繋がる典型的なコードです。

```rust
// C/C++では動くが、実行時バグになるコード
// Rustではコンパイルエラーになります
let mut v = vec![1, 2, 3];
let first = &v[0];     // v[0]への不変の参照（借用）を取る

// この時点でvは不変の借用がされているため、変更ができない
v.push(4);             // vを変更しようとする → コンパイルエラー！

println!("{}", first); // もし上記が許されると、vのメモリ再確保により
                       // firstが無効なメモリを指す危険がある
```

#### 2. ゼロコスト抽象化

高レベルな抽象化を使っても、Rustは手書きのC言語と同等の高速なコードを生成します:

```rust
// こう書いても...
let sum: i32 = (0..1000)
    .filter(|x| x % 2 == 0)
    .map(|x| x * x)
    .sum();

// コンパイル後は単純なループと同じ速度
```

他の高水準言語では、このような抽象化（C#のLINQ、JavaのStreamなど）が若干のオーバーヘッドを持つことがありますが、Rustではその心配がありません。

#### 3. 優れたFFI

Ruby, Python, Node.jsなどの他言語から、Rust製のコードを効率的に呼び出すための拡張機能を簡単に作成できます:

```rust
// LexerKitの ext/lexer_kit_rust/src/fast_stream.rs より（抜粋）
/// `#advance`: moves to the next token. Returns self.
fn advance(_: &Ruby, this: Value) -> Result<Value, Error> {
    stream(this)?.data().buffer.borrow_mut().advance();
    Ok(this)
}

pub(crate) fn init(ruby: &Ruby, lexer_kit: RModule) -> Result<(), Error> {
    let class = lexer_kit.define_data_class(ruby, "LexStream", None)?;
    // ...
    class.define_method("advance", method!(advance, 0))?; // Rubyの LexStream#advance になる
    // ...
    Ok(())
}
```

これは、RustがGCを持たず、C言語互換のメモリレイアウトを持つため、他言語のランタイムに干渉せずにネイティブな拡張として統合できるからです。

LexerKitは、Rubyとやりとりする部分をNupurという層（`vendor/nupur`）を通して書いています。
詳しくは第8章で扱います。

---

## 1.2 なぜLexerKitでRustを使うのか

LexerKitは字句解析ライブラリです。入力テキストを高速にトークン列に分解します。

### 純粋Rubyの問題

```ruby
# Rubyで字句解析を書いた場合
def tokenize(input)
  tokens = []
  pos = 0
  while pos < input.length
    # ここでRubyのオブジェクト生成が発生
    # GC圧力が高い
    tokens << Token.new(...)
  end
  tokens
end
```

問題点:
- **GC圧力**: `Token.new`でループの度にRubyのオブジェクトが生成されます。オブジェクトが増えると、ガベージコレクション（GC）が頻繁に発生し、アプリケーション全体が一時停止するため、パフォーマンスが低下します。
- **メソッド呼び出しオーバーヘッド**: Rubyのような動的言語は、メソッド呼び出しがCやRustのような静的言語に比べて遅い傾向があります。
- **境界チェック**: `input[pos]`のようなアクセスのたびに、配列の範囲内かどうかのチェックが実行時に行われ、これも僅かながらオーバーヘッドになります。

### Rustによる問題解決

```rust
// Rustでの字句解析
pub fn collect_tokens(prog: &CompiledProgram, bytes: &[u8])
    -> Result<Vec<(u16, usize, usize)>, &'static str>
{
    let mut tokens = Vec::new();
    // トークン収集中にRubyのGCを発生させず、高速かつ安全に処理
    Ok(tokens)
}
```

### 実際のパフォーマンス

LexerKitのベンチマーク結果:

| 実装 | 処理速度 |
|------|----------|
| 純Ruby (re2c生成) | 1.0x (基準) |
| Rust VM | 5〜10x 高速 |

---

### LexerKitのアーキテクチャ概要

LexerKitでは、RubyとRustが以下のように役割分担をしています。

```
┌──────────────────┐      ┌─────────────────────────┐      ┌──────────────────┐
│                  │      │     LexerKit (Gem)      │      │                  │
│   Rubyの世界     │      ├─────────────────────────┤      │    Rubyの世界    │
│ (アプリケーション) │  →  │ 1. Rubyから文字列を受け取る │  →  │ トークン列を返す │
│                  │      │ 2. Rustコードを呼び出す   │      │ (Rubyオブジェクト) │
└──────────────────┘      │                         │      └──────────────────┘
                          │        ↓ (FFI)          │
                          │                         │
                          │  ┌───────────────────┐  │
                          │  │   Rustの世界      │  │
                          │  │ (ネイティブ拡張)  │  │
                          │  │                   │  │
                          │  │ - 高速な字句解析  │  │
                          │  │ - GC停止なし      │  │
                          │  └───────────────────┘  │
                          └─────────────────────────┘
```

- **Rubyの世界**: アプリケーションコードは普段通りRubyで書きます。
- **LexerKit (Gem)**: RubyとRustの橋渡しをします。Rubyの文字列をRustが扱える形式に変換し、結果をRubyのオブジェクトに戻します。
- **Rustの世界**: パフォーマンスが重要な字句解析の処理は、すべてRust側で実行されます。これにより、RubyのGCの影響を受けずに高速な処理が可能です。

この構成により、開発者はRustを意識することなく、RubyのGemとして高速な字句解析器の恩恵を受けることができます。

---

## 1.3 他の言語との比較

あなたが知っている言語との違いを確認しましょう。

### メモリ管理の比較

| 言語 | メモリ管理方式 | 安全性保証 |
|------|---------------|-----------|
| **C** | 手動 (malloc/free) | なし |
| **C++** | 手動 + RAII | 部分的 |
| **Go** | GC | ランタイム |
| **Ruby/Python/JS** | GC | ランタイム |
| **Rust** | 所有権システム | **コンパイル時** |

### FFI（外部言語連携）の比較

| 言語 | Ruby拡張の作りやすさ |
|------|---------------------|
| **C** | 直接書ける（unsafe） |
| **C++** | 複雑（C ABI変換が必要） |
| **Go** | cgo経由（オーバーヘッド大） |
| **Rust** | rb-sysの上のバインディング（magnus、LexerKitが使うNupurなど）で安全に書ける |

### 構文の似ている部分

もし以下の言語を知っていれば、Rustの構文は馴染みやすいです:

```rust
// C/C++に似ている部分
fn add(a: i32, b: i32) -> i32 { // 関数定義（C: int add(int a, int b)）
  return a + b;                // return文
}
struct Point { x: i32, y: i32 } // 構造体（C: struct Point { int x, y; }）

// JavaScript (ES6+) に似ている部分
let x = 42;             // let束縛（JSのconstに近い、再代入不可）
let mut y = 10;         // let mut束縛（JSのletに近い、再代入可能）
const Z: i32 = 100;     // 定数（JSのconstと同様）
let closure = |a, b| a + b; // アロー関数ライクなクロージャ

// Rubyに似ている部分
let numbers = vec![1, 2, 3];
numbers.iter().map(|x| x * 2); // ブロック/クロージャ構文（Rubyの .map { |x| ... } とほぼ同じ）
let result = if x == 42 {      // if式（Rubyと同様、式なので値を返す）
  "this"
} else {
  "that"
};

// Go/Swiftに似ている部分
// 型が後ろに来るスタイル
let name: &str = "Rust";
// エラーハンドリングの考え方（戻り値でエラーを表現する）
// fn do_something() -> Result<Success, Error>
```

---

## 1.4 この章のまとめ

✅ **Rustは「安全で高速」を両立する言語**
- GCなしでメモリ安全
- コンパイル時にバグを検出
- C言語と同等の速度

✅ **LexerKitがRustを使う理由**
- 字句解析中にRubyのGCを発動させない
- ネイティブ速度で実行
- Ruby拡張として簡単に統合

✅ **他言語からの移行**
- C/C++経験者: メモリ管理が自動化される
- Ruby/Python経験者: GCがなくても安全に書ける
- Go経験者: エラー処理の考え方は似ている

---

## 確認問題

1. RustとC言語の最大の違いは何でしょうか？
2. LexerKitでRustを使う主な理由を2つ挙げてください
3. 「ゼロコスト抽象化」とは何を意味しますか？

<details>
<summary>回答を見る</summary>

1. **メモリ安全性の保証方法**。Cは実行時にバグが発生しうるが、Rustはコンパイル時に検出する。

2.
   - GCなしで高速に実行できる
   - メモリ安全なので、バッファオーバーランなどのバグが起きない

3. 高レベルな抽象化（イテレータ、クロージャなど）を使っても、実行時のオーバーヘッドがないこと。コンパイル後は手書きの低レベルコードと同等の速度になる。

</details>

---

[← 目次](./README.md) | [第2章: 基本文法クイックツアー →](./02-basic-syntax.md)
