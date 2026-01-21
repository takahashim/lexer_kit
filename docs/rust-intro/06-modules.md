# 第6章: モジュールとファイル構成

[← 第5章](./05-error-handling.md) | [目次](./README.md) | [第7章 →](./07-performance.md)

---

## この章で学ぶこと

- `mod` でモジュールを宣言
- `use` でインポート
- `pub` で公開
- ファイル分割のルール

---

## 6.1 モジュールとは

モジュールはコードを整理する単位です。Rubyのモジュール/名前空間、Pythonのモジュールに似ています。

### 基本構文

```rust
// 同一ファイル内でモジュールを定義
mod math {
    pub fn add(a: i32, b: i32) -> i32 {
        a + b
    }

    fn internal() {
        // pubがないので非公開
    }
}

fn main() {
    let result = math::add(1, 2);  // パス指定で呼び出し
    // math::internal();  // エラー: 非公開
}
```

### 公開: `pub`

デフォルトは非公開。`pub` を付けると公開されます:

```rust
mod outer {
    pub mod inner {
        pub fn public_fn() {}
        fn private_fn() {}  // inner の中からのみアクセス可
    }

    pub struct PublicStruct {
        pub public_field: i32,
        private_field: i32,  // 構造体は公開でもフィールドは非公開にできる
    }
}
```

### インポート: `use`

```rust
mod math {
    pub fn add(a: i32, b: i32) -> i32 { a + b }
    pub fn sub(a: i32, b: i32) -> i32 { a - b }
}

// 個別にインポート
use math::add;

// 複数をまとめてインポート
use math::{add, sub};

// 全部インポート（非推奨）
use math::*;

fn main() {
    let x = add(1, 2);  // math:: なしで呼べる
}
```

---

## 6.2 ファイル分割

### 基本ルール

Rustのモジュールシステムはファイル構造と連動しています:

```
src/
├── lib.rs        # クレートルート（ライブラリ）または main.rs（バイナリ）
├── foo.rs        # mod foo; で読み込み
└── bar/
    ├── mod.rs    # mod bar; で読み込み
    └── baz.rs    # bar/mod.rs から mod baz; で読み込み
```

### 単一ファイルモジュール

```rust
// src/lib.rs
mod vm;       // src/vm.rs を読み込む
mod types;    // src/types.rs を読み込む

// src/vm.rs
pub fn step() {
    // ...
}

// src/types.rs
pub struct VmState {
    // ...
}
```

### ディレクトリモジュール

```rust
// src/lib.rs
mod dfa;  // src/dfa/mod.rs を読み込む

// src/dfa/mod.rs
mod table;   // src/dfa/table.rs を読み込む

pub use table::DfaTable;  // 再エクスポート

// src/dfa/table.rs
pub struct DfaTable {
    // ...
}
```

### パスの種類

```rust
// クレートルートから
use crate::vm::step;

// 親モジュールから
use super::helper;

// 外部クレートから
use magnus::Ruby;
```

---

## 6.3 LexerKitのモジュール構成

```
ext/lexer_kit_rust/src/
├── lib.rs           # エントリポイント
├── deserializer.rs  # Ruby→Rust変換
├── dfa.rs           # DFA実行
├── fast_stream.rs   # LexStream実装
├── opcodes.rs       # オペコード実装
├── trie.rs          # Trie辞書検索
├── types.rs         # データ構造定義
└── vm.rs            # VM実行エンジン
```

### lib.rs

```rust
// モジュール宣言
mod deserializer;
mod dfa;
mod fast_stream;
mod opcodes;
mod trie;
mod types;
mod vm;

// 外部クレートからのインポート
use magnus::{function, method, prelude::*, Error, Ruby};
use std::cell::RefCell;

// 内部モジュールからのインポート
use types::CompiledProgram;
```

### テスト時の公開制御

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

## 6.4 可視性のまとめ

| 修飾子 | 可視範囲 |
|--------|---------|
| なし（デフォルト） | 同じモジュール内のみ |
| `pub` | どこからでも |
| `pub(crate)` | 同じクレート内のみ |
| `pub(super)` | 親モジュールまで |

```rust
mod outer {
    mod inner {
        pub fn public_everywhere() {}
        pub(crate) fn public_in_crate() {}
        pub(super) fn public_in_outer() {}
        fn private() {}
    }

    fn test() {
        inner::public_everywhere();  // ✅
        inner::public_in_crate();    // ✅
        inner::public_in_outer();    // ✅
        // inner::private();         // ❌
    }
}
```

---

## 6.5 preludeパターン

よく使う型を一括インポートするパターン:

```rust
// magnus クレートの prelude
use magnus::prelude::*;

// これにより TryConvert, IntoValue などが使える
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
