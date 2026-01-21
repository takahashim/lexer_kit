# 第8章: RubyとRustの連携（FFI）

[← 第7章](./07-performance.md) | [目次](./README.md) | [第9章 →](./09-patterns.md)

---

この章では、異なるプログラミング言語間でコードを呼び出すための技術である **Foreign Function Interface (FFI)** について学びます。特に、RubyアプリケーションからRustの高性能なコードを利用するための具体的な方法に焦点を当てます。

LexerKitはRubyの字句解析ライブラリですが、その中核部分がパフォーマンスのためにRustで書かれています。この連携を実現しているのがFFIです。

## この章で学ぶこと

- **FFIの基礎**: RustがC言語互換のライブラリを生成する方法
- **`rb-sys`**: RubyのC APIを直接呼び出す低レベルな方法と、その注意点
- **`magnus`**: `rb-sys` の上に構築された、より安全でRustらしい高レベルラッパー
- **Ruby GCとの連携**: FFIにおいてRubyのガベージコレクションを正しく扱う方法
- **LexerKitでの実践**: `rb-sys` と `magnus` がLexerKitでどのように使い分けられているか

---

## 8.1 `rb-sys`: RubyのC APIを直接叩く

`rb-sys` クレートは、Rubyの内部で使われているC APIをそのままRustから呼び出せるようにした低レベルなバインディングです。Rubyの挙動を完全に制御できる反面、Rustの安全保障の多くが失われます。

### `VALUE` 型と型安全性

Rubyのオブジェクトは、C APIではすべて `VALUE` という単一の型で表現されます。これは `void*` に近い概念で、実際のRubyのオブジェクト（整数、文字列、配列、ハッシュなど）を指すポインタです。

```rust
// rb_sys::VALUE は usize 相当（プラットフォーム依存）
// 64-bit環境では 8バイト、32-bit環境では 4バイト
// rb_sys クレートで定義されている

// RubyのC APIでは、すべてのオブジェクトがこのVALUE型で扱われる
// 例えば、rb_sys::rb_str_new("hello") は VALUE を返す
// rb_sys::rb_int2inum(42) も VALUE を返す
```

RubyのC APIでは、どの `VALUE` がどのような種類のRubyオブジェクトを指しているのかは実行時までわかりません。そのため、`VALUE` を間違った種類のオブジェクトとして扱っても、コンパイラは何も警告してくれません。これは**型安全性が全くない**ことを意味します。

### GC (ガベージコレクション) との連携

Rubyのオブジェクトはガベージコレクタによって自動的にメモリが管理されます。Rust側で `VALUE` を直接操作する際に最も注意すべき点の一つが、このGCとの連携です。

もしRust側で `VALUE` を長期的に保持した場合、RubyのGCはその `VALUE` がRust側でまだ使われていることを知らないため、**勝手にメモリを解放してしまう可能性**があります。これは**use-after-free**を引き起こし、プログラムをクラッシュさせます。

**安全な運用のためには、Rust側で保持する `VALUE` は必ずRubyのGCに「まだ使われている」と認識させる必要があります。** 主な方法は以下の通りです。
1.  **Rubyのオブジェクトにインスタンス変数として格納する**: 最も一般的な方法。親となるRubyオブジェクトがGCされるまで、子オブジェクトも保護されます。
2.  **GCにマークを付ける**: Rust側で直接 `VALUE` を保持する構造体の場合、RubyのGCフックを使って「この `VALUE` はまだ生きている」とGCに伝える必要があります。`magnus`のような高レベルラッパーはこれを自動で行ってくれます。

```rust
// ❌ 危険な例: Rustの構造体が直接VALUEを保持すると、GCによって解放される可能性がある
struct BadHolder {
    value: rb_sys::VALUE,
}

// ✅ 安全な例: Rubyのオブジェクト(obj)にインスタンス変数として格納
unsafe { // FFI操作はunsafeブロック内で実行される
    let obj_self: rb_sys::VALUE = /* ... Rubyから渡されたselfなど ... */;
    let input_value: rb_sys::VALUE = /* ... Rubyの文字列など ... */;

    let ivar_id = rb_sys::rb_intern(c"@input".as_ptr()); // @inputというインスタンス変数IDを取得
    rb_sys::rb_ivar_set(obj_self, ivar_id, input_value); // obj_selfにinput_valueを格納
    // これで input_value は obj_self がGCされるまで保護される
}
```

### `unsafe` な操作

`rb-sys` を使うコードのほとんどは `unsafe` ブロックで囲む必要があります。これは、Rustコンパイラがこれらの操作の安全性を検証できないためです。生ポインタの操作、GCとの連携、型変換など、すべてプログラマが責任を持って安全性を保証しなければなりません。

```rust
unsafe {
    // 整数の生成
    let num = rb_sys::rb_int2inum(42);

    // 文字列の生成 (Rustの文字列リテラルはC文字列に変換)
    let str = rb_sys::rb_str_new_cstr(c"hello".as_ptr());

    // 配列の生成と追加
    let arr = rb_sys::rb_ary_new();
    rb_sys::rb_ary_push(arr, num);

    // Rubyオブジェクトのメソッド呼び出し
    // obj: レシーバ、rb_intern: メソッド名（シンボル）、2: 引数の数、...: 引数
    let result = rb_sys::rb_funcall(obj, rb_sys::rb_intern(c"method_name".as_ptr()), 0);
}
```

---

## 8.2 `magnus`: Rustの安全性をRubyへ

`rb-sys` が低レベルなC APIバインディングだったのに対し、`magnus` は `rb-sys` の上に構築された高レベルなラッパーです。`magnus` を使うことで、Rustの型システムや借用チェッカの恩恵を受けながら、より安全でRustらしいコードでRubyの拡張を記述できます。

### 型安全なラッパー

`magnus` は `VALUE` 型をRustの具体的な型（`RArray`, `RString` など）にマッピングし、自動的に型変換やGCとの連携を処理してくれます。これにより、Rustコンパイラが型チェックや借用チェックを行うことが可能になり、実行時エラーのリスクを大幅に減らせます。

```rust
use magnus::{Ruby, RArray, RString, Error, IntoValue};

fn create_array(ruby: &Ruby) -> Result<RArray, Error> {
    let arr = ruby.ary_new(); // 型安全な新しいRuby配列を作成
    arr.push(42)?;            // i32 は自動的にRubyのFixnumへ変換
    arr.push("hello")?;       // &str は自動的にRubyのStringへ変換
    Ok(arr)
}
```

### Rustの構造体をRubyクラスとして公開

`#[magnus::wrap]` マクロを使うと、Rustの構造体を簡単にRubyのクラスとして公開できます。このマクロはGCとの連携（Rubyから参照されている間はRustの構造体が解放されないようにする）も自動的に処理してくれます。

```rust
use magnus::{method, function, prelude::*};

#[magnus::wrap(class = "MyClass")] // MyClassというRubyクラスとしてラップ
struct MyClass {
    value: i32,
}

impl MyClass {
    // Rubyから呼び出されるコンストラクタ（Rubyの `MyClass.new` に対応）
    fn new(value: i32) -> Self {
        Self { value }
    }

    // Rubyのインスタンスメソッド `value` に対応
    fn get_value(&self) -> i32 {
        self.value
    }

    // Rubyのインスタンスメソッド `value=` に対応
    fn set_value(&mut self, value: i32) {
        self.value = value;
    }
}

// Rubyの初期化時に呼ばれる関数 (gemの読み込み時に実行)
#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let class = ruby.define_class("MyClass", ruby.class_object())?;
    class.define_singleton_method("new", function!(MyClass::new, 1))?; // クラスメソッドとして登録
    class.define_method("value", method!(MyClass::get_value, 0))?;      // インスタンスメソッドとして登録
    class.define_method("value=", method!(MyClass::set_value, 1))?;     // インスタンスメソッドとして登録
    Ok(())
}
```

### `magnus` と `rb-sys` の比較

| 観点 | `magnus` | `rb-sys` |
|---|---|---|
| 安全性 | **高**（型安全、借用チェック） | **低**（unsafe必須、型安全性なし） |
| パフォーマンス | **高**（最小限のオーバーヘッド） | **最高**（C API直接呼び出し） |
| 使いやすさ | **高**（Rustらしい書き方） | **低**（C APIそのまま、C言語レベルの知識が必要） |
| 柔軟性 | **中**（提供される機能の範囲内） | **最高**（Rubyのあらゆる内部機能にアクセス可能） |

**結論**: ほとんどのケースでは `magnus` を使うべきです。`rb-sys` は、`magnus` が対応していない特殊なケースや、LexerKitのLexStreamのように「1フレームの実行にかかる時間を極限まで削りたい」といった非常にパフォーマンスがクリティカルな部分でのみ検討します。

---

## 8.3 LexerKitにおけるRuby-Rust連携の実践

LexerKitは、これまでに学んだ `magnus` と `rb-sys` を賢く使い分け、Rubyの使いやすさとRustのパフォーマンスを両立しています。

### 全体のアーキテクチャ

LexerKitのRuby-Rust連携は以下の図のように機能します。

```
Ruby側                          Rust側
──────                          ──────
CompiledProgram ───────────► RustHandle  (magnus)
      │                            │
      │ load_rust_native()         │
      └────────────────────────────┘

      │ stream(input)
      ▼
    Runner ◄─────────────────► LexStream (rb-sys)
      │                            │
      │ eof?, advance, etc.        │
      └────────────────────────────┘
```

### `RustHandle`: `magnus` による安全なデータ保持

`CompiledProgram` のような、複雑だが頻繁に低レベル操作をしないデータ構造は `magnus` の `#[magnus::wrap]` を使ってRuby側に公開されています。これにより、Rustの構造体がRubyのGCによって誤って解放されないように安全に保持され、Rubyのコードからは通常のRubyオブジェクトのように扱えます。

```rust
// lib.rsより
#[magnus::wrap(class = "LexerKit::IR::RustHandle", free_immediately, size)]
struct RustHandle {
    prog: RefCell<CompiledProgram>,  // コンパイル済みプログラム
}

impl RustHandle {
    fn load_from_ruby(rb_data: RHash) -> Result<Self, Error> {
        // RubyのHashからCompiledProgramを構築
        let prog = deserializer::parse_ruby_data(rb_data)?;
        Ok(Self {
            prog: RefCell::new(prog),
        })
    }
}
```

### `LexStream`: `rb-sys` による超高速トークナイズ

一方、字句解析のコアロジックである `LexStream` は、トークンの読み出しを極めて高速に行う必要がある部分です。このため、`magnus` のオーバーヘッドを避け、`rb-sys` を直接使ってRubyのC APIを叩いています。

`LexStream` は `FastTokenBuffer` を内部に保持し、事前に一括収集されたトークンデータを効率的にRuby側へ提供します。入力文字列はRubyのインスタンス変数に格納することでGCから保護されています。

```rust
// fast_stream.rsより（rb-sys使用）

// LexStream は FastTokenBuffer をラップしたシンプルな構造
pub struct LexStream {
    buffer: FastTokenBuffer,
}

// RubyのC APIの規約に従い、`unsafe extern "C"` で定義
// advance メソッド: 次のトークンに進む
unsafe extern "C" fn lex_stream_advance(slf: VALUE) -> VALUE {
    // TypedData から LexStream へのポインタを取得
    let stream = get_stream(slf);
    // バッファのインデックスを進める（内部で境界チェック済み）
    (*stream).buffer.advance();
    slf  // メソッドチェーン用に self を返す
}

// eof? メソッド: 終端に達したかどうか
unsafe extern "C" fn lex_stream_eof(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    if (*stream).buffer.eof() {
        Qtrue as VALUE
    } else {
        Qfalse as VALUE
    }
}
```

---

## 8.4 この章のまとめ

✅ **FFIの基礎**
- Rustは C ABI 互換のライブラリを生成できる
- `cdylib` で動的ライブラリをビルド

✅ **`rb-sys`**
- Ruby C API の低レベルバインディング
- 全て `unsafe`、型安全性なし
- 最大のパフォーマンスと柔軟性

✅ **`magnus`**
- 安全な高レベルラッパー
- 型安全、借用チェック適用
- Rustらしい書き方

✅ **Ruby GCとの連携**
- `VALUE` をRust側で長期保持する際はGC保護が必須
- インスタンス変数への格納やGCマークで対応

---

## 8.5 確認問題

1. `rb-sys` と `magnus` の主な違いは何ですか？

2. 次のコードはなぜ危険ですか？
   ```rust
   struct Holder {
       ruby_obj: rb_sys::VALUE,
   }
   ```

3. LexerKitで `rb-sys` を直接使っている部分はどこですか？なぜ `magnus` を使わないのですか？

<details>
<summary>回答を見る</summary>

1.
   - **`rb-sys`**: Ruby C API の生のバインディング。`unsafe` 必須、型安全性なし、最高のパフォーマンスと柔軟性。
   - **`magnus`**: `rb-sys` の安全なラッパー。型安全、Rustの借用チェック適用、若干のオーバーヘッドがあるがRustらしい書き方。

2. **GCされる可能性がある**。Rust側で `VALUE` を直接保持しても、RubyのGCはその `VALUE` がRust側でまだ使われていることを知らないため、回収されメモリが解放されてしまうことがあります。

3. **`LexStream` (fast_stream.rs)** で使われています。理由は、トークナイズ処理が非常に頻繁に呼び出されるため、`magnus` のオーバーヘッドを避け、最大限のパフォーマンスを得るためです。

</details>

---

[← 第7章](./07-performance.md) | [目次](./README.md) | [第9章: LexerKitのコードパターン →](./09-patterns.md)
