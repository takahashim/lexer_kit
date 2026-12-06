# 第6章: モジュールとファイル構成

[← 第5章](./05-error-handling.md) | [目次](./README.md) | [第7章 →](./07-performance.md)

---

## この章で学ぶこと

- `mod` でモジュールを宣言
- `use` でインポート
- `pub` で公開
- ファイル分割のルール

---

## 6.1 クレートとモジュールツリー

Rustのコードは**クレート (Crate)** という単位でコンパイルされます。クレートにはライブラリクレートとバイナリクレートの2種類があります。

各クレート内では、コードは「**モジュールツリー (module tree)**」と呼ばれる階層構造で管理されます。

- **クレートルート**: ツリーの最上位。
  - バイナリクレートの場合: `src/main.rs`
  - ライブラリクレートの場合: `src/lib.rs`
- **モジュール (`mod`)**: ツリーの各ノード。他のモジュールや、関数、構造体などの「アイテム」を含むことができます。

**重要な考え方**: クレート内に存在するモジュールツリーは**常に1つ**です。ファイル分割は、このツリーの各部分をどのファイルに記述するか、というルールに過ぎません。

```
crate (クレートルート)
 └── front_of_house (モジュール)
     ├── hosting (モジュール)
     │   ├── add_to_waitlist (関数)
     │   └── seat_at_table (関数)
     └── serving (モジュール)
         ├── take_order (関数)
         └── serve_order (関数)
```

この章では、このモジュールツリーをどのように定義し、ファイルに分割し、アイテム間の可視性を制御するかを学びます。

## 6.2 モジュールの定義 (`mod`) とインポート (`use`)

### `mod`: モジュールツリーの構築

`mod` キーワードは2つの役割を持ちます。

1.  **インラインでモジュールを定義する**

```rust
mod front_of_house {
    pub mod hosting { // `pub` で子モジュールを公開
        pub fn add_to_waitlist() {}
    }
}
```

2.  **別ファイルの内容をモジュールとして読み込む**

    `mod front_of_house;` と書くと、コンパイラは `front_of_house.rs` または `front_of_house/mod.rs` を探し、その内容を `front_of_house` モジュールとしてツリーに組み込みます。（詳細はファイル分割のセクションで解説します）

### `pub`: アイテムの公開

モジュール内のアイテム（関数、構造体、モジュールなど）は、デフォルトで**非公開（プライベート）**です。つまり、親モジュールや他のモジュールからはアクセスできません。

アイテムを公開するには `pub` キーワードを付けます。

```rust
mod math {
    pub fn add(a: i32, b: i32) -> i32 {
        internal_helper(a, b)
    }

    fn internal_helper(a: i32, b: i32) -> i32 { // 非公開
        a + b
    }
}

fn main() {
    let result = math::add(1, 2); // OK
    // let result = math::internal_helper(1, 2); // ❌ エラー！非公開
}
```

### `use`: パスをスコープに持ち込む

`mod` がモジュールツリーを**構築**するのに対し、`use` は単に**パスを現在のスコープに持ち込む**ためのショートカットです。

`use` を使わなくても、常にフルパス `crate::module::function()` でアイテムを呼び出すことは可能です。`use` は、そのパスを短縮して書けるようにする便益を提供します。

```rust
mod math {
    pub fn add(a: i32, b: i32) -> i32 { a + b }
    pub fn sub(a: i32, b: i32) -> i32 { a - b }
}

// `math::add` というパスを `add` という名前でスコープに持ち込む
use crate::math::add;

// 複数のパスをまとめて持ち込む
use crate::math::{add, sub};

// モジュールごと持ち込む
use crate::math;

fn main() {
    // `use` のおかげで `math::` を省略できる
    let x = add(1, 2);
    let y = sub(1, 2);

    // モジュールごと use した場合はこう書く
    let z = math::add(3, 4);
}
```

#### 慣習
- 関数を `use` する場合は、関数名まで指定するのが一般的です (`use crate::math::add;`)。
- 構造体やenumを `use` する場合は、その名前まで指定します (`use std::collections::HashMap;`)。
- 同じ名前のアイテムが2つある場合は、親モジュールを `use` するか (`use crate::math;`)、`as` で別名を付けます (`use crate::math::add as math_add;`)。

---

## 6.3 ファイルへの分割

モジュールツリーが大きくなると、すべてを1つのファイルに記述するのは非現実的です。Rustでは、モジュールツリーの構造をファイルシステムの構造に対応させることができます。

### ルール

`mod my_module;` という宣言があった場合、コンパイラは以下の順でファイルを探します。

1.  **`my_module.rs`** (同じディレクトリにあるファイル)
2.  **`my_module/mod.rs`** (同じディレクトリにある `my_module` ディレクトリの中の `mod.rs`)

現代のRustでは、`my_module.rs` スタイルが推奨される傾向にあります。`mod.rs` は多くのファイルを開いた時に名前が重複して紛らわしいためです。

### ステップ・バイ・ステップの例

`src/main.rs` にあったコードを、ファイルに分割していく過程を見てみましょう。

#### Step 1: すべてが `main.rs` にある状態

```rust
// src/main.rs
mod front_of_house {
    pub mod hosting {
        pub fn add_to_waitlist() {}
    }
}

fn main() {
    front_of_house::hosting::add_to_waitlist();
}
```

#### Step 2: `front_of_house` モジュールを別ファイルに切り出す

1.  `front_of_house` モジュールの内容を `src/front_of_house.rs` にコピーします。
2.  `main.rs` の `mod front_of_house { ... }` を `mod front_of_house;` に置き換えます。

```rust
// src/main.rs
mod front_of_house; // "front_of_house.rs" を探して読み込む

fn main() {
    front_of_house::hosting::add_to_waitlist();
}
```

```rust
// src/front_of_house.rs
// このファイルが `front_of_house` モジュールの中身になる
pub mod hosting {
    pub fn add_to_waitlist() {}
}
```

#### Step 3: さらに `hosting` モジュールをサブディレクトリに切り出す

1.  `hosting` モジュールの内容を `src/front_of_house/hosting.rs` にコピーします。
2.  `front_of_house.rs` の `pub mod hosting { ... }` を `pub mod hosting;` に置き換えます。

```rust
// src/front_of_house.rs
pub mod hosting; // "front_of_house/hosting.rs" を探して読み込む
```

```rust
// src/front_of_house/hosting.rs
pub fn add_to_waitlist() {}
```

これで、最終的なファイル構造は以下のようになります。

```
src/
├── main.rs
├── front_of_house.rs
└── front_of_house/
    └── hosting.rs
```

モジュールツリーの構造とファイルシステムの構造が対応していることが分かります。

## 6.4 パスによるアイテムの参照

モジュールツリー内のアイテムを指し示すには、**パス (path)** を使います。パスは、ファイルシステムのパスと似た考え方です。

### パスの種類

1.  **絶対パス (Absolute Path)**: `crate` キーワードでクレートルートから始めます。
2.  **相対パス (Relative Path)**: `self` (現在のモジュール) または `super` (親モジュール) から始めます。

ファイルシステムに例えると、
- `crate` は `/` (ルートディレクトリ)
- `super` は `..` (親ディレクトリ)
- `self` は `.` (カレントディレクトリ)

に相当します。

```rust
mod front_of_house {
    pub mod hosting {
        pub fn add_to_waitlist() {}
    }
}

fn eat_at_restaurant() {
    // 絶対パス
    crate::front_of_house::hosting::add_to_waitlist();

    // 相対パス
    front_of_house::hosting::add_to_waitlist();
}

mod customer {
    fn order() {
        // 親モジュール(crate)のeat_at_restaurantを呼ぶ
        super::eat_at_restaurant();

        // 自分自身のモジュール内の関数を呼ぶ
        self::place_order();
    }

    fn place_order() {}
}
```

**原則として、ライブラリなどでは再利用性を高めるために絶対パス (`crate::...`) を使うのが良いとされています。**

---

## 6.3 LexerKitのモジュール構成

```
crates/lexer_kit_core/src/   # Rubyに依存しない中核
├── lib.rs           # モジュールの公開
├── types.rs         # データ構造定義
├── vm.rs            # VM実行エンジン
├── opcodes.rs       # オペコード実装
├── dfa.rs           # DFA実行エンジン
├── trie.rs          # Trie辞書検索
├── format.rs        # プログラムのバイナリの読み込み
├── token_buffer.rs  # トークン列のバッファ
└── safety_test.rs   # Miriで流す安全性のテスト

ext/lexer_kit_rust/src/      # Ruby拡張（lexer_kit_coreを呼ぶ層）
├── lib.rs           # エントリポイント
└── fast_stream.rs   # LexStream実装
```

### lib.rs

中核の `crates/lexer_kit_core/src/lib.rs` は、モジュールを宣言して公開します。

```rust
pub mod dfa;
pub mod format;
pub mod opcodes;
pub mod token_buffer;
pub mod trie;
pub mod types;
pub mod vm;

#[cfg(test)]
mod safety_test;

pub use format::{decode_program, DecodeError};
pub use token_buffer::TokenBuffer;
```

拡張の `ext/lexer_kit_rust/src/lib.rs` は、別のcrateになった中核を `use` で取り込みます。

```rust
mod fast_stream;

// 別のcrate（lexer_kit_core）からのインポート
use lexer_kit_core::types::CompiledProgram;
use lexer_kit_core::vm;
// Rubyバインディング層（vendor/nupur）からのインポート
use nupur::args::string_arg;
use nupur::method;
use nupur::rb::object::{ivar_get, ivar_set};
use nupur::rb::{
    prelude::*, Builtin, DataClass, Error, HiddenId, IntoValue, RArray, RString, RbConst, Ruby,
    Value,
};
use nupur::typed::{Birth, Payload, Typed, TypedType};
use std::sync::OnceLock;
```

`nupur` は、Rubyとやりとりするための層を `vendor/nupur` に置いたcrateです（第8章参照）。

### テスト時の公開制御

中核を別のcrateに分ける前の拡張は、テストのときだけモジュールを公開していました。
今の中核はモジュールを常に `pub` にしているので、この書き方は使っていません。

```rust
// 通常は非公開
#[cfg(not(test))]
mod dfa;

// テスト時は公開
#[cfg(test)]
pub mod dfa;
```

`#[cfg(test)]` は「テストビルド時のみ」という条件付きコンパイルです。

### 再エクスポート

```rust
// types.rs の VmState を lib.rs でも公開
pub use types::VmState;

// これにより外部から crate::VmState でアクセス可能
```

---

## 6.5 可視性とプライバシー

`pub` キーワードでアイテムを公開できることを見ましたが、Rustはより細かい可視性の制御を提供します。

| 修飾子 | 可視範囲 | 主な用途 |
|---|---|---|
| (なし) | `self` | 同じモジュール内のプライベートな実装詳細。 |
| `pub` | どこからでも | クレートの公開API。 |
| `pub(crate)` | クレート内全体 | クレート内部でのみ共有したいヘルパー関数や型。公開APIには含めたくないが、複数のモジュールで使いたい場合に便利。 |
| `pub(super)` | 親モジュールまで | 特定の親モジュールとその子モジュール群でのみ共有される実装詳細。 |

### `pub` の対象

`pub` は `struct` や `enum` にも付けられますが、その中身はまた別です。
- `pub struct`: 構造体自体は公開されますが、フィールドは個別に `pub` を付けないと非公開のままです。これにより、フィールドの値を直接変更させず、コンストラクタやメソッド経由でのみ操作を許可する、というカプセル化が実現できます。
- `pub enum`: enumを公開すると、そのすべてのバリアントも公開されます。

```rust
pub struct Breakfast {
    pub toast: String,
    seasonal_fruit: String, // 非公開
}

impl Breakfast {
    pub fn summer(toast: &str) -> Breakfast {
        Breakfast {
            toast: String::from(toast),
            seasonal_fruit: String::from("peaches"), // 内部で非公開フィールドを設定
        }
    }
}

// 別のモジュールから...
// let mut meal = Breakfast::summer("Rye");
// meal.toast = String::from("Wheat"); // OK
// meal.seasonal_fruit = String::from("apple"); // ❌ エラー！非公開フィールド
```

---

## 6.5 preludeパターン

よく使う型を一括インポートするパターン:

```rust
// nupur クレートの prelude（ext/lexer_kit_rust/src/lib.rs でも使っている）
use nupur::rb::prelude::*;

// これにより Module, Object, ReprValue, TryConvert のトレイトのメソッドが使える
```

自分で定義する場合:

```rust
// src/prelude.rs
pub use crate::types::{VmState, CompiledProgram, Instruction};
pub use crate::vm::{step, collect_tokens};

// 使用側
use crate::prelude::*;
```

---

## 6.6 この章のまとめ

✅ **`mod` でモジュール宣言**
- `mod foo;` で `foo.rs` または `foo/mod.rs` を読み込む
- ファイル構造とモジュール構造が連動

✅ **`use` でインポート**
- `use crate::module::item;` でクレートルートから
- `use super::item;` で親モジュールから
- `use external_crate::item;` で外部クレートから

✅ **`pub` で公開**
- デフォルト非公開
- `pub` で公開
- `pub(crate)` でクレート内のみ公開

✅ **LexerKitの構成**
- `lib.rs` がエントリポイント
- 各機能が独立したモジュール
- テスト時に公開範囲を変更

---

## 確認問題

1. 次のファイル構造で、`main.rs` から `helper::format` 関数を呼び出すコードを書いてください:
   ```
   src/
   ├── main.rs
   └── helper.rs  # pub fn format() { ... }
   ```

2. `pub(crate)` と `pub` の違いは何ですか？

3. LexerKitの `lib.rs` で `#[cfg(test)] pub mod dfa;` としている理由は何ですか？

<details>
<summary>回答を見る</summary>

1. **`mod` と `use` を使う**:
   ```rust
   // main.rs
   mod helper;  // helper.rs を読み込む

   fn main() {
       helper::format();
   }
   ```
   または:
   ```rust
   mod helper;
   use helper::format;

   fn main() {
       format();
   }
   ```

2.
   - `pub`: どこからでもアクセス可能（他のクレートからも）
   - `pub(crate)`: 同じクレート内からのみアクセス可能（外部クレートからは不可）

3. **テストから内部モジュールにアクセスするため**。通常ビルドでは非公開にしてカプセル化を維持しつつ、テスト時には公開してユニットテストを書けるようにしています。

</details>

---

[← 第5章](./05-error-handling.md) | [目次](./README.md) | [第7章: パフォーマンスと安全性 →](./07-performance.md)
