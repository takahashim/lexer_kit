# 第8章: FFIとRuby拡張

[← 第7章](./07-performance.md) | [目次](./README.md) | [第9章 →](./09-patterns.md)

---

## この章で学ぶこと

- FFI（Foreign Function Interface）の基礎
- rb-sys: Ruby C APIの低レベルバインディング
- magnus: 安全な高レベルラッパー
- LexerKitでのRuby連携パターン

---

## 8.1 FFIとは

FFI（Foreign Function Interface）は、異なるプログラミング言語間でコードを呼び出す仕組みです。

```
┌─────────┐     FFI      ┌─────────┐
│  Ruby   │ ◄─────────► │  Rust   │
└─────────┘              └─────────┘
```

Rustは C ABI（Application Binary Interface）と互換性があり、C言語として動作するライブラリを作れます。

### cdylib

```toml
# Cargo.toml
[lib]
crate-type = ["cdylib"]  # 動的ライブラリとしてビルド
```

これにより `liblexer_kit_rust.dylib`（macOS）や `lexer_kit_rust.so`（Linux）が生成されます。

---

## 8.2 rb-sys: 低レベルAPI

`rb-sys` は Ruby の C API を直接呼び出すためのクレートです。

### 基本概念

```rust
use rb_sys;

// VALUE: Rubyオブジェクトを表すポインタ
// 64-bit環境では u64 と同じサイズ
let value: rb_sys::VALUE;

// Rubyオブジェクトは全てVALUE型で表現
// - 整数
// - 文字列
// - 配列
// - オブジェクト
// 全て同じ型なので、型安全性はない
```

### 基本操作

```rust
unsafe {
    // 整数の生成
    let num = rb_sys::rb_int2inum(42);

    // 文字列の生成
    let str = rb_sys::rb_str_new_cstr(c"hello".as_ptr());

    // 配列の生成
    let arr = rb_sys::rb_ary_new();
    rb_sys::rb_ary_push(arr, num);

    // メソッド呼び出し
    let result = rb_sys::rb_funcall(obj, rb_sys::rb_intern(c"method_name".as_ptr()), 0);

    // インスタンス変数の設定
    let ivar_id = rb_sys::rb_intern(c"@value".as_ptr());
    rb_sys::rb_ivar_set(obj, ivar_id, num);

    // インスタンス変数の取得
    let value = rb_sys::rb_ivar_get(obj, ivar_id);
}
```

### 注意点

- **全て `unsafe`**: Rustコンパイラは安全性を保証できない
- **型安全性なし**: 全て VALUE 型、間違った操作も実行時までわからない
- **GCとの連携**: Rubyオブジェクトの寿命管理が必要

---

## 8.3 magnus: 安全なラッパー

`magnus` は `rb-sys` を安全にラップした高レベルAPIです。

### 型安全なラッパー

```rust
use magnus::{Ruby, RArray, RString, Error, IntoValue};

fn create_array(ruby: &Ruby) -> Result<RArray, Error> {
    // 型安全な配列操作
    let arr = ruby.ary_new();
    arr.push(42)?;                    // i32を自動変換
    arr.push("hello")?;               // &strを自動変換
    Ok(arr)
}
```

### クラス定義

```rust
use magnus::{method, function, prelude::*};

// Rustの構造体をRubyクラスとしてラップ
#[magnus::wrap(class = "MyClass", free_immediately, size)]
struct MyClass {
    value: i32,
}

impl MyClass {
    fn new(value: i32) -> Self {
        Self { value }
    }

    fn get_value(&self) -> i32 {
        self.value
    }

    fn set_value(&mut self, value: i32) {
        self.value = value;
    }
}

// Rubyに公開
#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let class = ruby.define_class("MyClass", ruby.class_object())?;
    class.define_singleton_method("new", function!(MyClass::new, 1))?;
    class.define_method("value", method!(MyClass::get_value, 0))?;
    class.define_method("value=", method!(MyClass::set_value, 1))?;
    Ok(())
}
```

### magnus vs rb-sys

| 観点 | magnus | rb-sys |
|------|--------|--------|
| 安全性 | 型安全、Rustの借用チェック | unsafe必須 |
| パフォーマンス | 若干のオーバーヘッド | 最小限 |
| 使いやすさ | Rustらしい書き方 | C APIそのまま |
| 柔軟性 | 制限あり | 何でもできる |

**LexerKitでの使い分け**:
- `magnus`: RustHandle、RustNative（型安全性を重視）
- `rb-sys`: LexStream（パフォーマンス重視）

---

## 8.4 VALUE と GC

### VALUE とは

Ruby の VALUE 型は、すべてのRubyオブジェクトを表す型です:

```rust
// 64-bit環境でのVALUE
type VALUE = u64;

// VALUEの内部構造（概念的）
// - 整数: 下位ビットがフラグ、上位ビットが値
// - オブジェクト: ヒープへのポインタ
// - nil, true, false: 特別な値
```

### GCとの連携

Rubyオブジェクトは GC によって管理されます。Rust側で参照を保持する場合は注意が必要です:

```rust
// ❌ 危険: VALUEをRust側で長期保持
struct BadHolder {
    value: rb_sys::VALUE,  // GCされる可能性がある
}

// ✅ 安全: インスタンス変数に格納
unsafe {
    let ivar_id = rb_sys::rb_intern(c"@input".as_ptr());
    rb_sys::rb_ivar_set(obj, ivar_id, input_value);
    // inputはobjが生きている間GCされない
}
```

### LexerKitのパターン

```rust
// fast_stream.rsより
unsafe extern "C" fn lex_stream_init(
    slf: rb_sys::VALUE,
    _klass: rb_sys::VALUE,
    program: rb_sys::VALUE,
    input: rb_sys::VALUE,
) -> rb_sys::VALUE {
    // inputをインスタンス変数に格納 → GCから保護
    rb_sys::rb_ivar_set(slf, IVAR_INPUT, input);

    // inputからバイト列を取得
    let ptr = rb_sys::rb_string_value_ptr(&input as *const _ as *mut _);
    let len = rb_sys::RSTRING_LEN(input) as usize;

    // バイト列へのポインタを保持
    // inputがGCされない限り有効
    // ...

    slf
}
```

---

## 8.5 LexerKitの Ruby-Rust 連携

### アーキテクチャ

```
Ruby側                          Rust側
──────                          ──────
CompiledProgram ───────────► RustHandle
      │                            │
      │ load_rust_native()         │
      └────────────────────────────┘

      │ stream(input)
      ▼
    Runner ◄─────────────────► LexStream
      │                            │
      │ eof?, advance, etc.        │
      └────────────────────────────┘
```

### RustHandle: データの保持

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

### LexStream: 高速トークナイズ

```rust
// fast_stream.rsより（rb-sys使用）
unsafe extern "C" fn lex_stream_advance(slf: rb_sys::VALUE) -> rb_sys::VALUE {
    let data = get_stream_data(slf);

    if (*data).done {
        return rb_sys::Qnil as rb_sys::VALUE;
    }

    // トークンバッファから次のトークンを取得
    // Ruby境界をまたがない高速な操作
    (*data).current_index += 1;

    if (*data).current_index >= (*data).token_count {
        (*data).done = true;
    }

    rb_sys::Qtrue as rb_sys::VALUE
}
```

---

## 8.6 この章のまとめ

✅ **FFI**
- Rustは C ABI 互換のライブラリを生成できる
- `cdylib` で動的ライブラリをビルド

✅ **rb-sys**
- Ruby C API の低レベルバインディング
- 全て `unsafe`、型安全性なし
- 最大のパフォーマンス

✅ **magnus**
- 安全な高レベルラッパー
- 型安全、借用チェック適用
- Rustらしい書き方

✅ **GC連携**
- VALUE を長期保持しない
- インスタンス変数に格納してGCから保護
- 参照の寿命に注意

---

## 確認問題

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
   - **rb-sys**: Ruby C API の生のバインディング。unsafe必須、型安全性なし、最高のパフォーマンス
   - **magnus**: rb-sys の安全なラッパー。型安全、Rustの借用チェック適用、若干のオーバーヘッド

2. **GCされる可能性がある**。Rust側で VALUE を保持しても、RubyのGCは知らないので回収されることがあります。安全に保持するには、インスタンス変数に格納するか、GCでマークする必要があります。

3. **LexStream（fast_stream.rs）**で使用しています。理由は:
   - トークナイズは非常に頻繁に呼び出される
   - magnus のラッパーのオーバーヘッドを避けたい
   - 直接 rb-sys を使うことで最大のパフォーマンスを得る

</details>

---

[← 第7章](./07-performance.md) | [目次](./README.md) | [第9章: LexerKitのコードパターン →](./09-patterns.md)
