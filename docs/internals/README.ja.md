# LexerKit 内部実装ドキュメント

このディレクトリはLexerKitの内部実装に関する技術仕様書用です。

## アーキテクチャ概要

```mermaid
flowchart TB
    subgraph "ユーザー層"
        A[DSL定義]
        B[.lkt1ファイル]
    end

    subgraph "コンパイル層"
        C[Builder]
        D[Compiler]
        E[RegexParser]
        F[NFA]
        G[DFABuilder]
    end

    subgraph "実行層"
        H[CompiledProgram]
        I[VM]
        J[DFATable]
    end

    subgraph "出力"
        K["トークン列"]
    end

    A --> C
    C --> D
    D --> E
    E --> F
    F --> G
    G --> J
    D --> H
    J --> H

    B --> H

    H --> I
    I --> K
```

## ドキュメント一覧

- [regex-to-dfa.ja.md](./regex-to-dfa.ja.md)  正規表現→DFA変換仕様（RegexParser、NFA、DFABuilder）
- [compiler.ja.md](./compiler.ja.md)  コンパイラ仕様（First-byte dispatch、Longest match、モード処理）
- [vm-execution.ja.md](./vm-execution.ja.md)  VM実行仕様（オペコードセマンティクス、DFA実行、停止条件）
- [vm_interface.md](./vm_interface.md)  RubyとネイティブVMの境界（英語）
- [rust-implementation.ja.md](./rust-implementation.ja.md)  Rust実装仕様（Rubyに依存しない中核 `lexer_kit_core` と、Nupur で書いたRuby拡張）

## データフロー

### コンパイル時

```mermaid
flowchart LR
    subgraph 入力
        A[token定義]
        B[mode定義]
        C[keyword定義]
    end

    subgraph 変換
        D[TokenDef]
        E[ModeDef]
        F[正規表現→DFA]
        G[リテラル→Trie]
    end

    subgraph 出力
        H[instructions]
        I[dfa_tables]
        J[jump_tables]
        K[constant_pool]
        L[keyword_tables]
    end

    A --> D --> F --> I
    A --> D --> G --> K
    B --> E --> H
    C --> L
    D --> H
    E --> J
```

### 実行時

```mermaid
flowchart LR
    subgraph 入力
        A[入力文字列]
        B[CompiledProgram]
    end

    subgraph 処理
        C[SWITCH_BYTE<br/>分岐]
        D[DFA_RUN<br/>正規表現マッチ]
        D2[DFA_RUN_IF_MATCH<br/>単一候補最適化]
        E[LITERAL_TRIE_RUN<br/>リテラルマッチ]
        F[SET_MATCH / COMMIT_BEST<br/>最良選択]
        G[EMIT<br/>トークン出力]
    end

    subgraph 出力
        H["(token_id, start, len)"]
    end

    A --> C
    B --> C
    C --> D
    C --> D2
    C --> E
    D --> F
    D2 --> G
    E --> F
    F --> G
    G --> H
```

どの入口でも、Rust側が入力全体のトークン列を先に集める。
`stream` はそのトークン列をバッファに持ち、Ruby側はそれを参照して先読み（peek）を行う。
`lowlevel_each` は集め終えたトークンを1つずつyieldする。
`tokenize` は平坦なArrayで受け取り、Ruby側で `Core::Token` を作る。

## 主要コンポーネント

### RegexParser

正規表現文字列を抽象構文木（AST）に変換します。

#### サポート機能
- 基本: `.`, `[abc]`, `[^abc]`, `[a-z]`
- 量指定子: `*`, `+`, `?`, `{n,m}`
- グループ: `(...)`, `(?:...)`
- 選択: `a|b`
- エスケープ: `\d`, `\w`, `\s`, `\xHH`, `\uHHHH`

### NFA (Non-deterministic Finite Automaton)

Thompson構築法でASTをNFAに変換します。

#### 特徴
- ε遷移による非決定的な状態遷移
- 各ASTノードをNFAフラグメントに変換
- O(n)の状態数（nはパターン長）

### DFABuilder

Subset ConstructionでNFAをDFAに変換します。

#### 最適化
- バイトクラス圧縮（256→少数のクラス）
- ワークリストアルゴリズム

### Compiler

Builder定義をIRに変換します。

#### 生成するもの
- バイトコード（instructions）
- ジャンプテーブル（first-byte dispatch用）
- リテラルTrie
- DFAテーブル
- キーワードテーブル

### VM (Virtual Machine)

IRを解釈実行してトークンを生成します。

#### 実装
- Rust実装で、VM は Ruby に依存しない `lexer_kit_core`（`crates/lexer_kit_core`）にあり、Ruby拡張（`ext/lexer_kit_rust`）は Nupur を通して呼ぶ
- Ruby側にあるのはデバッグ用の可視化と逆アセンブルのみ

## 用語集

| 用語 | 説明 |
|------|------|
| AST | Abstract Syntax Tree - 抽象構文木 |
| NFA | Non-deterministic Finite Automaton - 非決定性有限オートマトン |
| DFA | Deterministic Finite Automaton - 決定性有限オートマトン |
| Thompson構築法 | 正規表現→NFAの標準的なアルゴリズム |
| Subset Construction | NFA→DFAの標準的なアルゴリズム |
| ε遷移 | 入力を消費しない状態遷移 |
| ε-closure | ε遷移のみで到達可能な状態集合 |
| バイトクラス | 同じ遷移パターンを持つバイトのグループ |
| First-byte dispatch | 最初のバイトで候補を絞り込む最適化 |
| Longest match | 最長一致規則 |
| Trie | Prefix tree - 接頭辞木 |
| IR | Intermediate Representation - 中間表現 |
| VM | Virtual Machine - 仮想マシン |
| オペコード | VMの命令コード |

## 参考資料

- [flex](https://github.com/westes/flex)
- [re2c](https://re2c.org/) テストで使用
