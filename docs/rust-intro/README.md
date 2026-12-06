# LexerKitのRust実装を理解するためのRust入門

このチュートリアルは、プログラミング経験者がLexerKitのRust実装を読み解けるようになることを目標にしています。

## このガイドの対象者

- Ruby、Python、JavaScript、Go、C/C++などの経験がある方
- LexerKitのRust拡張コードを読んで理解したい方
- Rustを最短で「読める」ようになりたい方

**書かない**と決めたこと:
- 完全なRust入門（公式のThe Rust Bookがあります）
- LexerKitに無関係な機能（async/await、マクロ定義など）

## 学習の流れ

```
第1章 → 第2章 → 第3章 → ... → 第10章
  ↓       ↓       ↓              ↓
概要    文法   所有権          実践
```

各章は独立して読めますが、**第3章（所有権）は必読**です。

## 目次

| 章 | タイトル | 所要時間 | 難易度 |
|----|----------|----------|--------|
| [第1章](./01-overview.md) | Rustの全体像 | 10分 | ★☆☆ |
| [第2章](./02-basic-syntax.md) | 基本文法クイックツアー | 15分 | ★☆☆ |
| [第3章](./03-ownership.md) | 所有権と借用（最重要） | 25分 | ★★★ |
| [第4章](./04-collections.md) | 標準コレクション | 10分 | ★☆☆ |
| [第5章](./05-error-handling.md) | エラー処理 | 10分 | ★★☆ |
| [第6章](./06-modules.md) | モジュールとファイル構成 | 10分 | ★☆☆ |
| [第7章](./07-performance.md) | パフォーマンスと安全性 | 15分 | ★★☆ |
| [第8章](./08-ffi.md) | FFIとRuby拡張 | 20分 | ★★☆ |
| [第9章](./09-patterns.md) | LexerKitのコードパターン | 15分 | ★★☆ |
| [第10章](./10-next-steps.md) | 実践：コードを読んでみよう | 20分 | ★★☆ |
| [付録](./appendix.md) | Rust構文早見表 | - | - |

**合計: 約2.5時間**

## 今すぐ始める

[→ 第1章: Rustの全体像](./01-overview.md)

---

## 補足資料

### LexerKitのRustソースファイル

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
├── lib.rs           # エントリポイント（Nupurを通してRubyにクラスとメソッドを定義）
└── fast_stream.rs   # LexStream実装

vendor/nupur/                # Rubyバインディング層（Makiriからのコピー、rb-sysの上に構築）
```

### 外部リソース

- [The Rust Programming Language](https://doc.rust-lang.org/book/) - 公式チュートリアル
- [Rust by Example](https://doc.rust-lang.org/rust-by-example/) - 例題ベースの学習
- [Nupur の README](../../vendor/nupur/README.ja.md) - 拡張ライブラリが使うRubyバインディング層
- [rb-sys ドキュメント](https://docs.rs/rb-sys/) - Nupurの下にあるRuby C API バインディング
