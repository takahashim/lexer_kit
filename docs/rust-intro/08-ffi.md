# 第8章: RubyとRustの連携（FFI）

[← 第7章](./07-performance.md) | [目次](./README.md) | [第9章 →](./09-patterns.md)

---

この章では、異なるプログラミング言語間でコードを呼び出すための技術である **Foreign Function Interface (FFI)** について学びます。
特に、RubyアプリケーションからRustのコードを呼び出す方法に焦点を当てます。

LexerKitはRubyの字句解析ライブラリですが、その中核部分がパフォーマンスのためにRustで書かれています。
この連携を実現しているのがFFIです。

## この章で学ぶこと

- **FFIの基礎**: RustがC言語互換のライブラリを生成する方法
- **RubyのC API**: 拡張ライブラリが守らなければならない約束（`VALUE`、GC、例外、GVL）
- **Nupur**: LexerKitが使っている、C APIを安全なRustのAPIで包んだ層
- **LexerKitでの実践**: Rustの構造体をRubyのオブジェクトにする方法と、GVLを手放して字句解析する方法

---

## 8.1 RubyのC APIと、その約束

RubyのC拡張は、Rubyの処理系が公開しているC言語の関数（**C API**）を呼んでRubyのオブジェクトを作ったり読んだりします。
Rustは `crate-type = ["cdylib"]` を指定するとC互換の動的ライブラリを生成できるので、同じC APIを使ってRubyの拡張ライブラリを書けます。
LexerKitの `ext/lexer_kit_rust/Cargo.toml` もこの指定をしています。

C APIをRustから呼ぶための生のバインディングが **rb-sys** クレートです。
rb-sysはC APIの関数宣言をそのままRustに写したもので、呼び出しはどれも `unsafe` になります。
C APIを使うには、コンパイラが検査してくれない約束をいくつも守る必要があるからです。

### `VALUE` 型と型安全性

Rubyのオブジェクトは、C APIではすべて `VALUE` という単一の型で表現されます。
これは整数ほどの大きさの値で、実際のRubyのオブジェクト（整数、文字列、配列、ハッシュなど）を指します。

`VALUE` がどの種類のオブジェクトを指しているかは、実行時までわかりません。
文字列のつもりで配列の `VALUE` を渡しても、コンパイラは何も警告しません。

### GC (ガベージコレクション) との連携

Rubyのオブジェクトはガベージコレクタによって自動的にメモリが管理されます。
GCが調べるのは、Rubyのオブジェクトから参照されている値と、マシンスタック上にある値です。

もしRustの構造体のフィールドや `Vec` の中に `VALUE` を長期的に保持した場合、GCはその値がまだ使われていることを知りません。
GCがそのオブジェクトを回収すると、Rust側には解放済みのメモリを指す `VALUE` が残ります。
これが **use-after-free** で、プログラムのクラッシュにつながります。

Rubyのオブジェクトの中にRustのデータを持たせる仕組み（TypedData）では、GCがオブジェクトを調べるときに呼ぶ**マーク関数**を拡張ライブラリが用意します。
Rustのデータが別のRubyの値を生かしておきたいなら、マーク関数の中でその値をGCに報告しなければなりません。
報告を忘れても、コンパイルは通ってしまいます。

### 例外とpanic

Rubyの例外（raise）は、Cの `longjmp` で実装されています。
C APIの関数の多くは、引数が不正なときやメモリが足りないときにraiseします。
`longjmp` は途中のRustのフレームを飛び越えるので、そのフレームが持っていた値のデストラクタ（`Drop`）が実行されません。

逆向きの問題もあります。
Rustのpanicが巻き戻り（unwind）しながらCのフレームに到達すると、未定義動作になります。

### GVL

CRubyには **GVL**（Global VM Lock）があり、Rubyのオブジェクトに触れられるのはGVLを持っているスレッドだけです。
時間のかかる計算の間だけGVLを手放せば、そのあいだ他のRubyスレッドが動けます。
ただし、GVLを手放している間にRubyの値に触れてはいけません。

---

## 8.2 Nupur: C APIを型で包む

LexerKitの拡張ライブラリは、rb-sysを直接呼びません。
**Nupur** という層を通してRubyとやりとりします。
NupurはMakiriというプロジェクトのRubyバインディング層で、LexerKitはそのコピーを `vendor/nupur` に置いています。

層の構成は次のとおりです。

```
lexer_kit_rust   拡張ライブラリ（ext/lexer_kit_rust）
nupur            安全なAPI
nupur_sys        RubyのC API。rb-sysに依存する唯一のクレート
rb-sys           RubyのC API（生成されたバインディング）
```

`ext/lexer_kit_rust/Cargo.toml` の依存はNupurと `lexer_kit_core` だけで、rb-sysは書かれていません。
拡張ライブラリの中で `unsafe` を使うのは、Rubyから呼ばれる入口の `Init_lexer_kit_rust` の1か所だけです。

Nupurは8.1節の約束の多くを、型で表しています。
守らないコードは、コンパイルが通りません。

- **型付きのハンドル**: `VALUE` の代わりに `Value`、`RString`、`RArray` などの型を使います。
  メソッドが受け取るのは `Value` で、`string_arg` のような関数で型を確かめてから `RString` として扱います。
- **`Result` としての例外**: raiseし得るC APIの呼び出しは、Nupurの中で保護されていて、raiseは `Err(Error)` として返ります。
  メソッドが `Err` を返すと、すべてのRustのフレームが戻ったあとでNupurがRubyの例外としてraiseします。
- **panicの変換**: メソッドの中でpanicが起きると、Nupurはそれを捕まえて、拡張ライブラリが登録した内部エラーの例外としてraiseします。
- **GVLのトークン**: GVLを必要とする操作は、GVLを持っている証拠として、対象のRubyの値か、`&Ruby` 型の値（**トークン**）を要求します。
  トークンはRubyから呼ばれた入口でしか作れません。
  Rubyの値もトークンも `Send` ではないので、GVLを手放した処理の中には持ち込めません。
- **スロット**: Rustのデータを包んだRubyオブジェクトがRubyの値を生かしておくときは、Rustのデータではなく固定個数の**スロット**に値を入れます。
  スロットはNupurが自分でマークするので、拡張ライブラリはマーク関数を書きません。

型で表せない約束もあります。
たとえば、Rubyの値を `Vec` に入れないことや、GVLを手放した処理の中でRubyを呼ばないことです。
これらはMakiriのlint（`nupur_lints`）で検査します。
LexerKitでは `rake nupur:lint` で実行できます。

詳しい説明は [vendor/nupur/README.ja.md](../../vendor/nupur/README.ja.md) にあります。

> **補足**: RustでRubyの拡張を書くときによく使われるのは **magnus** クレートです。
> magnusはC APIの広い範囲を扱える汎用のバインディングで、引数の自動変換もあり、Nupurより短く書けます。
> Nupurは対象を必要なC関数に絞り、そのかわり上のような規則を型とlintで強制します。
> 両者の違いはNupurのREADMEの「Magnus との比較」にまとめられています。

---

## 8.3 LexerKitにおけるRuby-Rust連携の実践

LexerKitの拡張ライブラリは `ext/lexer_kit_rust/src/` の `lib.rs` と `fast_stream.rs` の2ファイルです。
字句解析のVMやトークンのバッファは、Rubyに依存しない `crates/lexer_kit_core` にあります。

### 全体のアーキテクチャ

LexerKitのRuby-Rust連携は以下の図のように機能します。

```
Ruby側                              Rust側（ext/lexer_kit_rust）
──────                              ──────
CompiledProgram
  │ load_rust_native(binary) ────► RustHandle（ProgramBox）を作り、
  │                                 隠しインスタンス変数 __lkt_rust__ に入れる
  │
  │ lowlevel_each
  │   each_rust_native(bytes) ───► ブロックに id, start, len を渡す
  │ tokenize
  │   lex_rust_native(bytes) ────► フラットなArray [id, start, len, ...]
  │
  │ stream(input)
  │   create_rust_stream(input) ──► LexStream（StreamBox）
  ▼
Runner ◄──── eof?, advance, ... ──► LexStream
```

`RustHandle` と `LexStream` は、どちらもRustの構造体を包んだRubyオブジェクトです。
どちらの構造体もRubyの値を持ちません。

### 初期化: `Init_lexer_kit_rust`

Rubyが拡張ライブラリを読み込むと、`Init_lexer_kit_rust` という名前のC関数を呼びます。
LexerKitはこの関数の中で、2つの関数を `run_init` に渡すだけです。

```rust
// lib.rsより
fn check(ruby: &Ruby) -> Result<(), Error> {
    nupur::abi::check_running_api("lexer_kit_rust", "rake compile")?;
    nupur::abi::check_raise_state(ruby)
}

fn init(ruby: &Ruby) -> Result<(), Error> {
    let lexer_kit = ruby.define_module("LexerKit")?;
    let internal = lexer_kit.define_error("InternalError", ruby.exception_exception())?;
    nupur::rb::error::INTERNAL_ERROR.set(internal)?;

    let ir = lexer_kit.define_module("IR")?;
    let handle = ir.define_data_class(ruby, "RustHandle", None)?;
    PROGRAM_CLASS.set(handle)?;

    // Included into CompiledProgram, defined in Ruby before the extension is loaded.
    let rust_native = ir.define_module("RustNative")?;
    rust_native.define_method("load_rust_native", method!(load_rust_native, 1))?;
    rust_native.define_method("rust_native_loaded?", method!(rust_native_loaded, 0))?;
    rust_native.define_method("lex_rust_native", method!(lex_rust_native, 1))?;
    rust_native.define_method("each_rust_native", method!(each_rust_native, 1))?;
    rust_native.define_method("create_rust_stream", method!(create_rust_stream, 1))?;
    // ...（RustNative を CompiledProgram に include する）

    fast_stream::init(ruby, lexer_kit)?;
    Ok(())
}

#[no_mangle]
#[allow(non_snake_case)]
pub extern "C" fn Init_lexer_kit_rust() {
    // SAFETY: Ruby calls `Init_lexer_kit_rust` on its thread, with the GVL held.
    unsafe { nupur::rb::method::run_init(check, init) };
}
```

`check` は、動いているRubyのAPIバージョン（`MAJOR.MINOR`）が拡張ライブラリをビルドしたときのものと同じかを確かめます（`check_running_api`）。
続く `check_raise_state` は、Nupurの保護の下で起きたraiseを例外として受け取れるかを確かめます。
どちらかが通らなければ、読み込みは `LoadError` になります。

`init` はRubyのクラスとモジュールを定義します。
最初に定義する `LexerKit::InternalError` は、panicを変換した先の例外です。
親クラスが `StandardError` ではなく `Exception` なので、ふつうの `rescue => e` では捕まりません。
拡張ライブラリの内部の不具合を、利用者の入力の誤りと同じように握りつぶされないようにするためです。

`method!(load_rust_native, 1)` は、Rustの関数を引数1個のRubyメソッドにする**トランポリン**を作ります。
トランポリンはトークン `&Ruby` を作って関数に渡し、返ってきた `Result` を、成功ならRubyの値に、`Err` ならraiseに変えます。

### `RustHandle`: Rustの構造体をRubyのオブジェクトにする

コンパイル済みプログラムは、Ruby側の `IR::Serializer` が作るバイナリとしてRustに渡され、`lexer_kit_core::decode_program` で `CompiledProgram` に戻されます。
デコードした結果は `ProgramBox` という構造体に入れ、`RustHandle` クラスのRubyオブジェクトで包みます。

```rust
// lib.rsより
/// A program decoded from its binary.
pub(crate) struct ProgramBox {
    prog: CompiledProgram,
}

impl Payload for ProgramBox {}

static PROGRAM: TypedType<ProgramBox> = TypedType::base(c"LexerKit::IR::RustHandle");
static PROGRAM_CLASS: RbConst<DataClass> = RbConst::new();
```

Rubyオブジェクトの中に入れるRustのデータを、Nupurでは**ペイロード**と呼び、`Payload` トレイトを実装させます。
`TypedType<ProgramBox>` は「`ProgramBox` を包んだオブジェクト」という種類を表す値で、オブジェクトを作るときと、渡された値がその種類かを確かめるときに使います。

オブジェクトを作るのは `load_rust_native` です。

```rust
// lib.rsより
fn load_rust_native(ruby: &Ruby, this: Value, binary: Value) -> Result<Value, Error> {
    let binary = string_arg(binary)?;
    // A closure, not the function: nupur_lints checks what a body lent the bytes calls.
    #[allow(clippy::redundant_closure)]
    let prog = binary
        .with_bytes(|bytes| lexer_kit_core::decode_program(bytes))
        .map_err(|e| Error::new(&INVALID_BINARY, format_args!("{e}")))?;
    let birth = Birth {
        klass: PROGRAM_CLASS.defined(ruby)?,
        data: ProgramBox { prog },
        roots: [],
    };
    let handle = PROGRAM.wrap::<Value>(ruby, birth)?;
    ivar_set(this, handle_ivar(ruby)?, handle.value())?;
    Ok(this)
}
```

順に見ていきます。

1. `string_arg(binary)?` で、引数が `String` であることを確かめます。
   違えば `TypeError` が `Err` として返り、`?` でそのまま呼び出し元に戻ります。
2. `with_bytes` は、Stringのバイト列をクロージャに貸し出します。
   デコードに失敗したら `LexerKit::InvalidBinaryError` にします。
   `INVALID_BINARY` は、`init` でこのクラスを入れておく `RbConst` です。
3. `Birth` は、新しいオブジェクトのクラス（`klass`）、ペイロード（`data`）、スロットの中身（`roots`）をまとめたものです。
   `ProgramBox` はRubyの値を生かしておく必要がないので、スロットは空（`[]`）です。
4. `PROGRAM.wrap` でオブジェクトを作り、`CompiledProgram` のインスタンス変数に入れます。

最後のインスタンス変数の名前は `__lkt_rust__` で、先頭に `@` がありません。
`@` で始まらない名前のインスタンス変数は、Rubyのコードからは `instance_variable_get` でも見えません。
`RustHandle` を外から差し替えられないように、隠しておくわけです。
`RustHandle` はRubyの `CompiledProgram` に参照されている限りGCに回収されないので、Rust側でGCのことを考える必要はありません。

`with_bytes` に渡すクロージャは `Send` でなければなりません。
トークン `&Ruby` もRubyの値も `Send` ではないので、このクロージャの中ではRubyのオブジェクトを作ることもRubyのメソッドを呼ぶこともできません。
貸し出しの間にStringが書き換えられたり移動したりしないのは、この制約のおかげです。
`decode_program` を直接渡さずにクロージャで包んでいるのは、lintがクロージャの本体を見て「Rubyを呼んでいないか」を検査するためです。

### `LexStream`: スロットで入力を生かしておく

`LexStream` は、1つの入力のトークンを先頭から順に、先読み付きで読み出すオブジェクトです。
ペイロードの `StreamBox` は、`lexer_kit_core` の `TokenBuffer` を持ちます。

```rust
// fast_stream.rsより
pub(crate) struct StreamBox {
    /// Borrowed only inside one method, which runs no Ruby code meanwhile.
    buffer: RefCell<TokenBuffer>,
    /// The buffer's heap bytes, fixed when it is made: what `memsize` reports, read in the GC.
    heap_bytes: usize,
}

impl Payload for StreamBox {
    fn memsize(&self) -> usize {
        std::mem::size_of::<Self>() + self.heap_bytes
    }
}

/// Slot 0 is the input String.
static STREAM: TypedType<StreamBox, 1> = TypedType::base(c"LexerKit::LexStream");
```

`LexStream#input` は元の入力文字列を返すので、`LexStream` は入力文字列を生かしておく必要があります。
しかし `StreamBox` のフィールドに `RString` を入れるわけにはいきません（8.1節のとおり、GCには見えないからです）。
そこで `TypedType<StreamBox, 1>` の `1` でスロットを1個用意し、作るときに `roots: [input]` で入力文字列を入れます。

```rust
// fast_stream.rsより
pub(crate) fn create(ruby: &Ruby, prog: &CompiledProgram, input: RString) -> Result<Value, Error> {
    let tokens = crate::lex(ruby, prog, input)?;
    let buffer =
        TokenBuffer::from_tokens(tokens).map_err(|e| Error::new(Builtin::RuntimeError, e))?;
    let birth = Birth {
        klass: STREAM_CLASS.defined(ruby)?,
        data: StreamBox {
            heap_bytes: buffer.heap_bytes(),
            buffer: RefCell::new(buffer),
        },
        roots: [input],
    };
    Ok(STREAM.wrap(ruby, birth)?.value())
}

/// `#input`: the String the stream was made from.
fn input(_: &Ruby, this: Value) -> Result<Value, Error> {
    Ok(stream(this)?.root::<0>())
}
```

スロットの値は、NupurがGCのときに自分でマークします。
拡張ライブラリはマーク関数を書かないので、マークし忘れることもありません。

`memsize` は、`ObjectSpace.memsize_of` などでRubyに報告するメモリ量です。
GCの最中に呼ばれるので、作ったときに計算した `heap_bytes` を返すだけにしています。

`StreamBox` が `TokenBuffer` を `RefCell` で包んでいるのは、ペイロードには共有参照（`&StreamBox`）でしかアクセスできないからです。
`advance` のように位置を進めるメソッドは、`borrow_mut()` で可変の借用を取ります。

```rust
// fast_stream.rsより
fn stream(this: Value) -> Result<Typed<StreamBox, 1>, Error> {
    STREAM.check(this)
}

/// `#advance`: moves to the next token. Returns self.
fn advance(_: &Ruby, this: Value) -> Result<Value, Error> {
    stream(this)?.data().buffer.borrow_mut().advance();
    Ok(this)
}
```

`STREAM.check(this)` は、`this` が本当に `LexStream` のオブジェクトかを確かめ、`Typed` ハンドルを返します。
ペイロードにはこのハンドルの `data()` を通してしかアクセスできません。
ハンドルが生きている間は、オブジェクトもGCから見える場所に残ります。

`LexStream` にはアロケータ（`allocate` の実装）がないので、`LexStream.new` は `TypeError` になります。
`LexStream` を作れるのは `CompiledProgram#create_rust_stream` だけです。

### 拡張ライブラリが実行するRubyのコード

LexerKitの拡張ライブラリは、Rubyのメソッドを呼びません。
実行するRubyのコードは、`lowlevel_each` に渡されたブロックだけです。

```rust
// lib.rsより
fn each_rust_native(ruby: &Ruby, this: Value, bytes: Value) -> Result<(), Error> {
    let bytes = string_arg(bytes)?;
    let handle = program_handle(ruby, this)?;
    let tokens = lex(ruby, &handle.data().prog, bytes)?;
    drop(handle);
    for (token_id, start, length) in tokens {
        let vals = [
            u32::from(token_id).into_value(ruby)?,
            start.into_value(ruby)?,
            length.into_value(ruby)?,
        ];
        #[cfg_attr(
            dylint_lib = "nupur_lints",
            allow(
                runs_callers_ruby,
                reason = "lowlevel_each's block, called for each token"
            )
        )]
        nupur::rb::method::yield_values(ruby, vals)?;
    }
    Ok(())
}
```

ブロックを呼ぶ前に、トークンをすべて `Vec` に集め終えています。
ブロックが動いている間、拡張ライブラリは文字列のバイト列も `RefCell` も借りていません。
そのため、ブロックの中で同じプログラムを使って字句解析し直しても、プログラムを読み込み直しても壊れません。
ブロックの中の例外や `break` は、`yield_values` から `Err` として返ります。
`?` で `Err` を返すと、途中のRustの値（トークンの `Vec`）は普通に解放されてから、Nupurが例外や `break` を続けます。

`yield_values` は、Rubyの `yield a, b, c` と同じく、値を別々の引数として渡します。
1つのArrayを渡す `yield_value` と違い、ブロックは3つの引数を持つlambdaでもかまいません。
ブロックを呼ぶ場所には、lint `runs_callers_ruby` の `allow` と、そこで呼ぶ理由を書きます。

`tokenize` はブロックを使いません。
`lex_rust_native` が全トークンを `[id, start, len, ...]` という1本のArrayで返し、Ruby側がそこから直接 `Token` を作ります。

Rustは全トークンを `[id, start, len, id, start, len, ...]` という1本のArrayにして返し、Rubyの `while` ループが3つずつ取り出してyieldします。
NupurのyieldはRubyに値を1つしか渡せないので、`|tok, start, len|` の3つを渡すにはこの形が素直です。
ブロックの中で利用者のコードが何をしても、Rustのフレームはすでに戻っているので影響を受けません。

整数の `Value` をいったんスタック上の配列 `chunk` にためているのは、GCがスタックを調べるからです。
`Vec<Value>` にためると、値はヒープに置かれてGCから見えなくなります（lintもこれを拒みます）。

### GVLを手放して字句解析する

字句解析の本体は `lib.rs` の `lex` 関数です。
入力の長さによって、2通りの読み方をします。

```rust
// lib.rsより
const GVL_RELEASE_MIN_BYTES: usize = 64 * 1024;

pub(crate) fn lex(
    ruby: &Ruby,
    prog: &CompiledProgram,
    input: RString,
) -> Result<Vec<(u16, usize, usize)>, Error> {
    let tokens = if input.len() < GVL_RELEASE_MIN_BYTES {
        input.with_bytes(|bytes| vm::collect_tokens(prog, bytes))
    } else {
        // A copy, not a loan: with the GVL released, another thread could change the String.
        let bytes = nupur::string::read_bytes(input)?;
        nupur::gvl::without_gvl(ruby, move || vm::collect_tokens(prog, &bytes))?
    };
    tokens.map_err(|e| Error::new(&VM_ERROR, e))
}
```

64 KiB未満の入力は、`with_bytes` でStringのバイト列をその場で借りて字句解析します。
短い入力では、GVLを手放して取り戻す手間のほうが字句解析より高くつくからです。

64 KiB以上の入力は、`read_bytes` でバイト列を `Vec<u8>` にコピーしてから、`without_gvl` の中で字句解析します。
GVLを手放している間は他のRubyスレッドが動くので、元のStringが書き換えられるかもしれません。
コピーを読めば、その影響を受けません。

`without_gvl` に渡すクロージャも `Send` でなければならず、トークン `&Ruby` を持ち込めません。
「GVLを手放している間にRubyに触れない」という8.1節の約束は、ここでは型によって守られています。
VMの `vm::collect_tokens` はRubyに依存しない `lexer_kit_core` の関数なので、もともとRubyに触れようがありません。

---

## 8.4 この章のまとめ

✅ **FFIの基礎**
- Rustは C ABI 互換のライブラリを生成できる
- `cdylib` で動的ライブラリをビルド

✅ **RubyのC API**
- オブジェクトはすべて `VALUE`。
  型の区別は実行時まで分からない
- GCに見えない場所に置いた `VALUE` は回収されうる
- raiseは `longjmp` で、Rustの `Drop` を飛び越える

✅ **Nupur**
- `Value` や `RString` などの型、`Result` で返る例外、panicの `LexerKit::InternalError` への変換
- GVLを持っている証拠としてのトークン `&Ruby`
- Rubyの値はペイロードに入れず、スロットに入れる（マークはNupurが行う）
- 型で表せない規則はlint（`rake nupur:lint`）で検査する

✅ **LexerKitでの実践**
- `RustHandle` は隠しインスタンス変数に入れ、`LexStream` はスロットに入力文字列を持つ
- 拡張ライブラリが実行するRubyのコードは `lowlevel_each` のブロックだけで、トークンを集め終えてから呼ぶ
- 64 KiB以上の入力はコピーしてGVLを手放して字句解析する

---

## 8.5 確認問題

1. 次のコードはなぜ危険ですか？
   ```rust
   struct Holder {
       ruby_obj: Value,
   }
   ```

2. `LexStream` は入力文字列をどうやってGCから守っていますか？

3. 64 KiB以上の入力で、Stringのバイト列を借りずにコピーするのはなぜですか？

<details>
<summary>回答を見る</summary>

1. **GCされる可能性がある**。
   GCはRustの構造体の中身を調べないので、`ruby_obj` が指すオブジェクトがまだ使われていることを知りません。
   回収されると、`ruby_obj` は解放済みのメモリを指します。
   Nupurでは、Rubyの値はスロットに入れます（ヒープに置く書き方はlintが拒みます）。

2. `TypedType<StreamBox, 1>` でスロットを1個持ち、作るときに `roots: [input]` で入力文字列を入れています。
   スロットの値はNupurがGCのときにマークします。

3. GVLを手放している間は他のRubyスレッドが動くので、元のStringが書き換えられるかもしれないからです。
   コピーしておけば、字句解析中のバイト列は変わりません。

</details>

---

[← 第7章](./07-performance.md) | [目次](./README.md) | [第9章: LexerKitのコードパターン →](./09-patterns.md)
