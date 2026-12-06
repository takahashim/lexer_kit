# Rust の中核の切り出し、Nupur による拡張の層、規則の表と Rust のコンパイラ

VM とコンパイラを Ruby に依存しない crate にまとめ、Ruby の拡張の層を Nupur で書き直す計画である。
字句解析器の定義は、宣言的な**規則の表**を唯一の入力にし、Ruby の DSL はそれを作る層にする。

## 目的

- Ruby と Rust の両方から、同じ成果物（LKB1）を同じ VM で実行できるようにする。
  natsuzora の Ruby 実装と Rust 実装が、同じ字句解析器を使えるようにするためである。
- Ruby がなくても、字句解析器を定義し、コンパイルできるようにする。
  今は、成果物を作れるのが Ruby の DSL とコンパイラの経路だけである。
- 正確さを保証する作業の土台にする。
  Verus で証明する対象（正規表現の構文解析、コンパイラ、VM）を、Ruby に依存しない1つの crate にまとめる。
- Ruby との境界の unsafe なコードを、Nupur の型と lint で守る。

意味の定義、検証済みの検査器、Verus による証明は、この計画の後に行う（「この計画の後」）。

## 今の構成

Rust のコードは `ext/lexer_kit_rust/src/` にあり、Ruby への依存は次のとおりである。

| ファイル | 内容 | Ruby への依存 |
|---|---|---|
| `types.rs`、`vm.rs`、`opcodes.rs`、`dfa.rs`、`trie.rs` | VM、命令、DFA、trie | なし |
| `lib.rs` | モジュールとクラスの定義（`RustHandle`、`RustNative`） | magnus |
| `deserializer.rs` | Ruby の Hash から `CompiledProgram` を組み立てる | magnus |
| `fast_stream.rs` | `LexStream` | rb-sys の C API を直接呼ぶ |
| `safety_test.rs` | 不正なデータに対する安全性のテスト | なし（コメントで境界に触れるだけ） |

成果物の読み込みは、次の経路をたどる。

1. Ruby の `Format::LKB1` が、コンテナ（ヘッダー、フラグ、SHA256、メタデータ）を読む。
2. Ruby の `IR::Serializer` が、ペイロードを `CompiledProgram` に戻す。
3. Ruby が `CompiledProgram` を Hash にして、Rust の `load_from_ruby` に渡す。
4. Rust の `deserializer.rs` が、Hash から VM の表を組み立てる。

Rust の側に、LKB1 のバイト列を直接読む関数はない。
このため、Ruby を介さずに成果物を実行することはできない。

成果物を作る経路も、Ruby だけである。
Ruby の DSL（`LexerKit.build`）、コンパイラ（`Builder::Compiler`、`DFA::*`、`Trie`）、直列化（`IR::Serializer`）を順に通る。
`exe/lexer_kit` の CLI も、この Ruby のコードを呼ぶ。
コンパイラと関連する IR、形式のコードは、Ruby で約4,400行ある。

成果物の形式には、LKB1 のほかに LKT1 がある。
LKT1 は、LKB1 と同じペイロードを deflate で圧縮し、base64 にして JSON に包んだ形式である。
natsuzora は、LKT1 の成果物をリポジトリに置いている（`ruby/lib/natsuzora/data/lexers/template.lkt1`、`contract.lkt1`）。

`fast_stream.rs` は、性能のために Ruby の C API を生のポインタで呼んでいる。
`LexStream.create` は、`CompiledProgram#stream` がスレッドローカル変数に置いたプログラムを取り出して使う。

## 目指す構成

```
Ruby の DSL ──┐
               ├→ 規則の表 ─[コンパイラ]→ LKB1 ─[VM]→ トークン列
Rust の API ──┘   （lexer_kit_core が、コンパイラと VM の両方を持つ）

crates/lexer_kit_core/      Ruby に依存しない crate（規則の表、正規表現の構文解析、コンパイラ、LKB1 の読み書き、VM）
ext/lexer_kit_rust/         Ruby の拡張。lexer_kit_core を呼ぶ薄い層で、Nupur で書く
vendor/nupur/               Nupur の写し（Makiri の固定したコミット）
```

### 規則の表

字句解析器の定義を、宣言的に書いたデータである。
- 内容は、モード、トークンの規則（名前、literal か正規表現の文字列か、動作）、keyword、delimited の設定である。
  今の `Builder`、`TokenDef`、`ModeDef` が持つ情報に当たる。
- 形式は JSON とし、文書と JSON Schema で定め、版を付ける。
  fmspec の IR（`docs/ir.md`、`docs/ir.schema.json`）と同じ扱いにする。
- 正規表現は、構文木ではなく文字列で持つ。
  構文解析を Rust の1か所にするためである。
  正規表現の構文は、文書で定める。
- 規則の表は、計画の後の検査器が照らす「定義」そのものでもある。
  意味の定義、検査器、コンパイラが、同じデータを見ることになる。

### lexer_kit_core

- `types.rs`、`vm.rs`、`opcodes.rs`、`dfa.rs`、`trie.rs` を移す。
- LKB1 のコンテナとペイロードを読む関数を、新しく書く。
- 規則の表を読み、LKB1 を作るコンパイラを、Ruby から移す。
  正規表現の構文解析、NFA と DFA の構築、最小化、trie、命令列の生成、直列化を含む。
- magnus、rb-sys、Nupur には依存しない。
- C の ABI も出さない。
  ほかの言語から使う必要が出たら、別の crate として FFI の層を足す。

公開する API は、次の程度にとどめる。

| API | 内容 |
|---|---|
| `Rules::from_json(&str)` | 規則の表を読み、検査する |
| `compile(&Rules)` | 規則の表をコンパイルし、プログラムを作る |
| `Program::to_lkb1()`、`Program::from_lkb1(&[u8])` | LKB1 に書き出す、LKB1 から検査したプログラムを作る |
| `tokenize(&Program, &[u8])` | 入力のバイト列を字句解析し、`(token_id, start, len)` の並びを返す |
| `TokenIterator` | 1トークンずつ取り出す |

Rust の利用者は、規則の表を JSON で書くか、Rust の builder API で作り、`build.rs` でコンパイルできる。
Ruby は要らない。

### Ruby の DSL

- `LexerKit.build` は、規則の表を作るだけの層にする。
- コンパイルは、拡張を通して `lexer_kit_core` のコンパイラに頼む。
- Ruby のコンパイラ（`Builder::Compiler`、`DFA::*`、`Trie`、`IR::Serializer`）は、Rust のコンパイラとの一致を確かめた後に消す。

### ext/lexer_kit_rust

- `lexer_kit_core` と Nupur に依存する。
  magnus と rb-sys には、直接は依存しない（rb-sys は Nupur の `nupur_sys` を通してだけ使う）。
- Ruby から渡すのは、Hash ではなく LKB1 のバイト列にする。
  Ruby の `CompiledProgram#to_binary` が作るバイト列を、そのまま渡す。
- `LexStream` は、Nupur の TypedData（`Typed` のハンドル）で表す。
  入力の String は、Nupur のスロット（`Root`）で保持する。
- 入力のバイト列は、Nupur の `string::read::with_locked_bytes` か `read_bytes` で読む。
  入力は不正な UTF-8 でもよいので、UTF-8 を検査する `read_utf8` は使わない。

## 段階

### 段階0：基準の測定

- `benchmark/` の `throughput.rb` と `api_comparison.rb` で、今の `stream`、`tokenize`、`lowlevel_each` の速さを測り、記録する。
- 段階4で、この記録と比べる。

Apple M2、Ruby 4.0.10 での記録（`benchmark/throughput.rb` の最大の入力）は次のとおりである。
同じ条件で繰り返すと、`stream` は数%ばらつく。

| 字句解析器と入力 | `stream` | `tokenize` | `lex_native` |
|---|---|---|---|
| JSON、50000 項目（3192.8 KB） | 62.1 MB/s | 18.5 MB/s | 78.2 MB/s |
| ECMAScript、50000 行（1437.7 KB） | 33.5 MB/s | 11.3 MB/s | 42.5 MB/s |

`benchmark/api_comparison.rb` では、`stream` が 10.1 ms、`tokenize` が 33.4 ms、`lowlevel_each` が 7.3 ms だった。

### 段階1：lexer_kit_core の切り出し

- Cargo のワークスペースに `crates/lexer_kit_core` を足し、Ruby に依存しない5つのファイルを移す。
- Kani のハーネス（`dfa.rs`、`opcodes.rs`、`trie.rs` の `#[cfg(kani)]`）と miri のテストも、一緒に移す。
- `safety_test.rs` のうち、Ruby に依存しないテストを中核に移す。
- 次のパスを、新しい場所に合わせて直す。
  - CI の miri の job の `working-directory`
  - CI の `formal-drift` の job の正規表現（`ext/lexer_kit_rust/src/(opcodes|dfa|trie|vm|types)\.rs`）
  - `formal/README.md` の「実装 → 見直すべき仕様の対応表」と、各仕様の「対応実装」
  - `formal/tla/*.tla` のコメントにある、実装のパス
- この段階では、拡張の層は magnus のまま、`lexer_kit_core` を呼ぶように変えるだけにする。
  振る舞いは変えない。

### 段階2：Rust で LKB1 を読む

- `lexer_kit_core` に、LKB1 のコンテナとペイロードを読む関数を書く。
  - コンテナは、Ruby の `Format::LKB1::Decoder` と同じ検査をする（マジック、ヘッダーの版、圧縮と暗号化のフラグの拒否、長さ）。
  - ペイロードは、Ruby の `IR::Serializer#decode` と同じ形式を読む。
  - 読み込みの後に、今の `deserializer.rs` と `safety_test.rs` が確かめている検査（ジャンプ先、表の番号、定数の範囲など）を行う。
- 2つの経路が同じプログラムを作ることを、テストで確かめる。
  - `spec/fixtures` と、テストで生成した定義をコンパイルする。
  - Ruby の Hash を経由する今の経路と、バイト列を直接読む新しい経路で、同じ入力を字句解析する。
  - 両方のトークン列が一致することを確かめる。
- 一致を確かめた後で、拡張の層の読み込みをバイト列の経路に切り替え、`deserializer.rs` の Hash の経路を消す。

段階2では、プログラムの本体（`IR::Serializer` の形式）の読み込みだけを書いた。
拡張には、Ruby が `CompiledProgram#to_binary` で作った本体を渡すので、LKB1 のコンテナ（ヘッダー、SHA256、メタデータ）を読む必要がないからである。
コンテナの読み込みは、natsuzora の成果物を Rust で読む段階5で書く。

切り替えの前に、2つの経路を比べた結果は次のとおりである。
- rspec の全体で、Hash で読み込んだプログラムと本体から読み込んだプログラムに同じ入力を与え、438 のプログラム、4,654 の入力（49,002 トークン）で結果が一致した。
- examples の4言語、natsuzora の2つの字句解析器（DSL から作ったものと、リポジトリの LKT1）、examples の LKT1 で、5,750 回の字句解析（829,160 トークン）の結果が一致した。

### 段階3：Nupur への置き換え

- fmspec の `rakelib/nupur.rake` に倣い、Nupur の写しを置く。
  - `vendor/nupur` と `vendor/nupur.sha256` を置き、Makiri のコミットを固定する。
  - rake の task として、`nupur:check`、`nupur:upstream`、`nupur:vendor`、`nupur:lint` を足す。
  - 写しは編集しない。
    変更は Makiri の側で行い、固定するコミットを上げる。
- `lib.rs` を、Nupur の `run_init`、`define_module`、`method!`、`function!` で書き直す。
- `docs/internals/rust-implementation.ja.md` と `docs/rust-intro/08-ffi.md` のコードの抜粋（magnus と、段階2で消した `deserializer.rs`）を、Nupur の形に書き直す。
- `fast_stream.rs` を、Nupur の TypedData で書き直す。
  - スレッドローカル変数によるプログラムの受け渡しをやめる。
    `LexStream` の作成時に、プログラムのハンドルを引数で受け取る。
  - `eof?`、`advance`、`token_id`、`start`、`len`、`peek_*` は、Nupur のメソッドとして定義する。
- 長い入力の字句解析で GVL を解放するかを検討する。
  Nupur の `gvl` の機能を使えば、解放中に Ruby を呼ばないことを型で保てる。
- CI に、Nupur の写しの検査（`nupur:check`）と lint（`nupur:lint`、`no_unwind`、`unsafe:boundaries`）を足す。
- 事前にコンパイルした gem（`native-gem.yml`、`release.yml`）が、Nupur を含めて作れることを確かめる。

### 段階4：性能の比較

- 段階0の記録と比べる。
- 遅くなった場合は、原因が Nupur の呼び出しの費用か、入力のコピーか、TypedData の参照かを切り分ける。
- 許容する範囲は、この段階の前に決める（「決めること」）。

### 段階5：natsuzora での利用

- natsuzora の Rust 実装を、`lexer_kit_core` に依存させる。
- natsuzora の成果物を、`include_bytes!` で埋め込む。
  今の成果物は LKT1 なので、次のどちらかにする（「決めること」）。
  - natsuzora の成果物を LKB1 に切り替える。
  - `lexer_kit_core` で LKT1 も読めるようにする。deflate と base64 の展開が要る。
- `lexer_kit_core` に、LKB1 のコンテナを読む関数を書く（段階2では本体だけを読む）。
- natsuzora の差分テストの生成器を使い、手書きの字句解析器と `lexer_kit_core` のトークン列を比べる。
  レンダリングの出力ではなく、トークン列を比べる。
- 手書きの字句解析器は、この計画の後の証明と検査がそろうまで、独立した比較の相手として残す。

この段階では、成果物は今までどおり Ruby で作る。
段階8の後は、natsuzora の Rust 実装が、規則の表から `build.rs` で成果物を作れるようになる。

### 段階6：規則の表

- 規則の表の形式を、文書と JSON Schema で定める。
  正規表現の構文（受け付ける構文と、受け付けない構文）も、ここで定める。
- Ruby の DSL が規則の表を出せるようにする（`LexerKit.build { ... }.to_rules` など）。
  コンパイラは、まだ Ruby のままにする。
- Ruby のコンパイラが、規則の表から成果物を作れるようにする。
  DSL から直接コンパイルした成果物と、規則の表を経由した成果物が、同じバイト列になることを確かめる。
- `spec/fixtures` と natsuzora の定義（`lexers/template.rb`、`contract.rb`）を、規則の表に書き出せることを確かめる。

### 段階7：Rust のコンパイラ

- `lexer_kit_core` に、規則の表を読むコードと、コンパイラを書く。
  Ruby の構成（正規表現の構文解析、NFA、部分集合構成、バイトの分類、最小化、trie、命令列の生成、直列化）をそのまま移す。
  アルゴリズムを変えるのは、一致を確かめた後にする。
- Ruby と Rust のコンパイラを、差分テストで比べる。
  - `spec/fixtures`、natsuzora の定義、テストで生成した規則の表をコンパイルする。
  - 同じ規則の表から作った2つの成果物で、同じ入力のトークン列が一致することを確かめる。
  - 成果物のバイト列そのものの一致は、目標にしない。
    状態の番号の付け方など、意味に関わらない違いを許すためである。
  - Ruby の直列化した成果物を Rust で読む組み合わせも、ここで確かめる（段階2の読み込みを使う）。
- 構文の誤り、規則の衝突（`Builder::ConflictDetector`）、検証（`Builder::Validator`）の報告も移す。
  誤りの種類と位置が、Ruby の版と一致することを確かめる。

### 段階8：Ruby の DSL のコンパイルを Rust に切り替える

- `LexerKit.build { ... }.compile` が、規則の表を拡張に渡し、Rust のコンパイラで成果物を作るようにする。
- Ruby のコンパイラ、構文解析、直列化を消す。
- `exe/lexer_kit` の CLI は、規則の表を入力に取れるようにする。
- Ruby の `Format::LKB1` と `Format::LKT1` の読み込みを残すかを決める（「決めること」）。
- `spec/` の、Ruby のコンパイラの内部を直接試しているテスト（`dfa_spec.rb`、`dfa_minimizer_spec.rb` など）を、Rust のテストに移すか、規則の表を通したテストに書き直す。

## この計画の後

この計画の後に、次の作業を行う。
どれも `lexer_kit_core` を対象にする。

1. 正規表現と字句解析の意味を、文書と Verus の spec 関数で定義する。
   定義の入力は、規則の表である。
2. 規則の表に対して、コンパイラが作った DFA の表と命令列を確かめる検査器を書き、その健全性を Verus で証明する。
   検査器は、LKB1 を読み込んだ後のプログラムに対して動かす。
3. `DfaTable::run`、`trie::run`、`scan_until` と、VM の命令を、Verus で証明する。
4. 必要なら、正規表現の構文解析とコンパイラも、Verus で証明する。
   段階7でどちらも Rust に移るので、対象にできる。

意味の定義では、次の点を決める必要がある。
このうちアンカーは、正規表現の構文を定める段階6で決める。
- `^` と `$` の扱い。今は、パターン全体が何にも一致しなくなる（`regex_parser.rb` は `byte: nil` の `Literal` にしている）。
- keyword の表を付けるトークン。今は、パターンが keyword の文字列に一致するすべてのトークン定義に付く（`Builder::Compiler#should_attach_keywords?`）。
  このため、str のモードの CONTENT でも keyword が解決される。
  `formal/tla/EndToEnd.tla` は、WORD にだけ適用している。
- `.` と否定の文字クラスを、バイトの単位とするか、文字の単位とするか。今はどちらもバイトの単位である。
- `/i`、`\w`、`\s` の範囲。今はどれも ASCII だけである。

## 決めること

- crate の名前と置き場所（`crates/lexer_kit_core` とするか）。
- `lexer_kit_core` を crates.io に出すか。
  natsuzora の Rust の crate を crates.io に出すなら、必要になる。
- Rust の側で、LKB1 の SHA256 を検証するか。
  検証するなら、SHA256 の実装の crate に依存する。
- natsuzora の成果物を LKB1 に切り替えるか、`lexer_kit_core` で LKT1 も読むか（段階5）。
- 規則の表の形式（段階6）。
  JSON とするか、規則の表の版をどう上げるか、Rust の builder API をどこまで用意するか。
- Ruby の `Format::LKB1`、`Format::LKT1`、`IR::Serializer` を残すか（段階8）。
  Rust に一本化すれば、成果物を読み書きする実装は1つになる。
  ただし、Ruby の側でメタデータを読む機能（`lexer_kit` の CLI など）をどうするかを決める必要がある。
- 段階4で許容する性能の範囲。
  段階8では、コンパイルの速さも比べる。
- Nupur の固定するコミット。
