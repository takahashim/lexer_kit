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

## 計画を始める前の構成

段階1を始める前の構成を記す。
段階1と段階2で変わった点は、「段階」に記す。

Rust のコードは `ext/lexer_kit_rust/src/` にあり、Ruby への依存は次のとおりである。

| ファイル | 内容 | Ruby への依存 |
|---|---|---|
| `types.rs`、`vm.rs`、`opcodes.rs`、`dfa.rs`、`trie.rs` | VM、命令、DFA、trie | なし |
| `lib.rs` | モジュールとクラスの定義（`RustHandle`、`RustNative`） | magnus |
| `deserializer.rs` | Ruby の Hash から `CompiledProgram` を組み立てる | magnus |
| `fast_stream.rs` | `LexStream` | rb-sys の C API を直接呼ぶ |
| `safety_test.rs` | 不正なデータに対する安全性のテスト | なし（コメントで境界に触れるだけ） |

成果物の読み込みは、次の経路をたどる。

1. Ruby の `Format::LKB1` が、コンテナ（ヘッダー、フラグ、SHA256、メタデータ）を読み、**本体**を取り出す。
2. Ruby の `IR::Serializer` が、本体を `CompiledProgram` に戻す。
3. Ruby が `CompiledProgram` を Hash にして、Rust の `load_from_ruby` に渡す。
4. Rust の `deserializer.rs` が、Hash から VM の表を組み立てる。

本体は、`IR::Serializer` が書くプログラムのバイト列で、`CompiledProgram#to_binary` が返す。
成果物は、本体をコンテナに包んだものである。

Rust の側に、成果物や本体のバイト列を直接読む関数はない。
このため、Ruby を介さずに成果物を実行することはできない。

成果物を作る経路も、Ruby だけである。
Ruby の DSL（`LexerKit.build`）、コンパイラ（`Builder::Compiler`、`DFA::*`、`Trie`）、直列化（`IR::Serializer`）を順に通る。
`exe/lexer_kit` の CLI も、この Ruby のコードを呼ぶ。
コンパイラと関連する IR、形式のコードは、Ruby で約4,400行ある。

成果物のコンテナには、LKB1 のほかに LKT1 がある。
LKT1 は、LKB1 と同じ本体を deflate で圧縮し、base64 にして JSON に包んだ形式である。
本体の先頭のマジックも `LKT1` だが、コンテナの LKT1 とは別のものである。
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
- 内容は、モード、トークンの規則（名前、パターン、動作）、keyword、delimited の設定である。
  今の `Builder`、`TokenDef`、`ModeDef` が持つ情報に当たる。
- パターンは、literal か、正規表現の文字列である。
  DSL の `LexerKit.utf8_range` は、正規表現の文字列を経ずに構文木を作るので、このどちらにも当たらない。
  その表し方は、段階6で決める。
- 形式は JSON とし、文書と JSON Schema で定め、版を付ける。
  fmspec の IR（`docs/ir.md`、`docs/ir.schema.json`）と同じ扱いにする。
- 正規表現は、構文木ではなく文字列で持つ。
  構文解析を Rust の1か所にするためである。
  正規表現の構文は、文書で定める。
- 規則の表は、計画の後の検査器が照らす「定義」そのものでもある。
  意味の定義、検査器、コンパイラが、同じデータを見ることになる。

### lexer_kit_core

- `types.rs`、`vm.rs`、`opcodes.rs`、`dfa.rs`、`trie.rs` を移す。
- LKB1 のコンテナと本体を読む関数を、新しく書く。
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
- Ruby から渡すのは、Hash ではなく本体のバイト列にする。
  Ruby の `CompiledProgram#to_binary` が作るバイト列を、そのまま渡す。
- `LexStream` は、Nupur の TypedData（`Typed` のハンドル）で表す。
  入力の String は、Nupur のスロット（`Root`）で保持する。
- 入力のバイト列は、短い入力なら Nupur の `RString::with_bytes` でコピーせずに読み、長い入力なら `read_bytes` でコピーする。
  入力は不正な UTF-8 でもよいので、UTF-8 を検査する `read_utf8` は使わない。
- 拡張は Ruby のブロックもメソッドも呼ばない。

## 段階

段階の状態と、前提にする段階は次のとおりである。

| 段階 | 状態 | 前提にする段階 |
|---|---|---|
| 0：基準の測定 | 済み | なし |
| 1：lexer_kit_core の切り出し | 済み | なし |
| 2：Rust で本体を読む | 済み | 1 |
| 3：Nupur への置き換え | 済み（事前コンパイルの gem は CI で確かめる） | 2 |
| 4：性能の比較 | まだ | 0、3 |
| 5：natsuzora での利用 | まだ | 2 |
| 6：規則の表 | まだ | なし |
| 7：Rust のコンパイラ | まだ | 2、6 |
| 8：Ruby の DSL のコンパイルを Rust に切り替える | まだ | 7 |

段階3と段階4（Nupur）、段階5（natsuzora）、段階6から段階8（規則の表とコンパイラ）は、互いを前提にしない。
目的の1つ目（Ruby と Rust の両方から、同じ成果物を同じ VM で実行する）は、段階5で達成する。
段階8で拡張に足すコンパイルの入口は、段階3が済んでいれば Nupur で書く。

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

### 段階2：Rust で本体を読む

- `lexer_kit_core` に、本体を読む関数（`decode_program`）を書く。
  - Ruby の `IR::Serializer#decode` と同じ形式を読む。
  - 読み込みでは、形式の構造を確かめる（各セクションの長さが範囲に収まること、セクションと全体がちょうど読み切られること、DFA の受理状態の番号が状態の数に収まること）。
  - 命令の引数（ジャンプ先、表の番号、定数の番号）は、読み込みでは確かめない。
    VM が命令を実行するときに確かめ、範囲の外の番号では表を読まない。
    消した `deserializer.rs` が確かめていたのも表の長さだけなので、この段階で検査は減っていない。
    読み込みの時点で命令の引数を確かめる検査は、段階5で書く。
- 切り替えの前に、2つの経路が同じプログラムを作ることを、テストで確かめる。
  - `spec/fixtures` と、テストで生成した定義をコンパイルする。
  - Ruby の Hash を経由するそれまでの経路と、本体を直接読む新しい経路で、同じ入力を字句解析する。
  - 両方のトークン列が一致することを確かめる。
- 一致を確かめた後で、拡張の層の読み込みを本体の経路に切り替え、`deserializer.rs` の Hash の経路を消す。

LKB1 のコンテナ（ヘッダー、SHA256、メタデータ）の読み込みは、この段階では書かない。
拡張には、Ruby が `CompiledProgram#to_binary` で作った本体を渡すので、コンテナを読む必要がないからである。
コンテナの読み込みは、natsuzora の成果物を Rust で読む段階5で書く。

切り替えの前に、2つの経路を比べた結果は次のとおりである。
- rspec の全体で、Hash で読み込んだプログラムと本体から読み込んだプログラムに同じ入力を与え、438 のプログラム、4,654 の入力（49,002 トークン）で結果が一致した。
- examples の4言語、natsuzora の2つの字句解析器（DSL から作ったものと、リポジトリの LKT1）、examples の LKT1 で、5,750 回の字句解析（829,160 トークン）の結果が一致した。

#### 切り替えの後に見つかった問題

切り替えの後で、大きさの上限を超える定義と、モードの番号について、4つの問題が見つかった。
1つ目は切り替えで起きた退行で、残りの3つは main にもある。
上の比較は、1つ目を、その大きさの定数を持つプログラムがなかったために見逃した。
残りの3つは、2つの経路が同じ命令列と同じ番号の付け方を使うので、経路の比較では検出できない。

- **65,535 バイトを超える定数**：コンパイルが `ArgumentError` になる。
  - `ConstantPool#to_binary` は、定数の長さを u16 で書く。
    Ruby の `pack("S>")` は、収まらない値を例外にせず、下位の 16 ビットだけを書く。
  - 先頭のバイトが同じ literal の trie は、1つの定数になる。
    たとえば、先頭のバイトが同じ 17 バイトの literal が 400 個あると、trie が 95,985 バイトになる。
  - 切り替えの前は、拡張への読み込みが Hash の経路だったので、成果物に保存しない限り、この定数は正しく渡っていた。
    切り替えの後は、`compile` が必ず `to_binary` を通る。
    `decode_program` は、長さの合わない本体を構造の誤りとして拒む。
  - 成果物に保存する経路は、切り替えの前から壊れている。
    main で同じプログラムを `to_binary` で書いて `from_binary` で読み戻すと、95,985 バイトの定数が 30,449 バイトになる。
- **1,016 個を超えるトークン**：誤りにならずに、違うトークン列になる。
  - 命令の引数には、2つの値を上位の 10 ビットと下位の 14 ビットに詰める形がある。
    トークンを発行する命令（`EMIT_AND_JUMP`）は、トークンの番号を上位の 10 ビットに書く。
    ユーザーのトークンの番号は 8 から始まるので、1,017 個目から収まらない。
  - コンパイラは、値が収まるかを確かめずに詰める。
  - literal のトークンが 1,017 個あると、最後のトークンが出力から消える。
    1,500 個あると、`T1499` が `T475` になる。
    正規表現のトークンでも同じである。
- **16,383 を超える命令の位置**：誤りにならずに、違うトークン列になる。
  - 同じ形の引数は、ジャンプ先を下位の 14 ビットに書く。
    命令が 16,384 個以上あると、その先の位置がジャンプ先に収まらず、あふれたビットが上位の値に混ざる。
  - 40 のモードを持ち、命令が 18,615 個ある定義では、位置 18,145 から始まるモードのトークンが `INVALID` になった。
    命令が 16,215 個の定義では、正しかった。
- **モードの番号の食い違い**：定義の順と違う順で参照したモードへ `push` すると、誤りにならずに、別のモードに入る。
  - コンパイラは、モードの番号を、最初に参照した順に付ける（`Builder::Compiler#ensure_mode_id`）。
  - 本体の `modes` のセクションは、コンパイルした順（定義の順）に並ぶ。
    `decode_program` は、消した `deserializer.rs` と同じく、この並びの順を番号として使う。
  - `first`、`second` の順に定義したモードを、default のモードが `second`、`first` の順に参照すると、`push: :second` が `first` に入る。
  - rspec の全体でコンパイルする 535 のプログラム、examples と natsuzora の定義、リポジトリにある成果物には、食い違いがない。
    このため、今のテストは、この問題を一度も通っていない。

examples の4言語と natsuzora の2つの字句解析器は、どの上限にも遠い。
最大でも、トークンが 133 個、命令が 192 個、定数が 292 バイトである。

#### 段階2の残り

段階3と段階5に進む前に、次を行った。

- 本体の形式の版を 4 に上げ、定数の長さを u32 にする。
  - Ruby の `IR::Serializer` は、版 4 だけを書く。
  - Ruby の `IR::Serializer#decode` と、LKB1 のヘッダーの検査（`Format::LKB1.decode`）は、版 3 と版 4 の両方を読む。
    0.6 以前の lexer_kit で作った成果物（natsuzora のリポジトリにあるものを含む）を、作り直さずに読めるようにするためである。
  - Rust の `decode_program` は、版 4 だけを読む。
    拡張が受け取るのは、Ruby が `to_binary` で書いた版 4 の本体だけだからである。
    版 3 の成果物は、Ruby が読み、版 4 で書き直して拡張に渡す。
  - `docs/ir-spec.ja.md` と `docs/ir-spec.md` の形式の記述を、版 4 に合わせる。
  - `CHANGELOG.md` に、形式の版を上げたことと、0.6 以前の lexer_kit が版 4 の成果物を読めないことを書く。
- モードの番号の食い違いを、コンパイラで直し、読み込みでは誤りにする。
  本体は、番号の順に並んだモードの名前（`mode_names`）と、名前と位置の組の並び（`modes`）の両方を持つ。
  2つの並びの順が違う本体では、`PUSH_MODE` の番号が、コンパイラの意図したモードと違うモードを指す。
  - コンパイラは、命令を作る前に、定義の順にモードの番号を付ける。
    こうすると、`mode_names` と `modes` が同じ順に並ぶ。
  - Rust の `decode_program` と Ruby の `IR::Serializer#decode` は、`modes` の名前の並びが `mode_names` と一致しない本体を、誤りとして拒む。
    並べ直して読むことはしない。
    並べ直して読むと、同じプログラムを表す本体が2通りになり、読み込みの実装がそれぞれ並べ直しを持つことになるからである。
  - `docs/ir-spec.ja.md` と `docs/ir-spec.md` に、2つの並びが同じ順であることを、形式の条件として書く。
  - 0.6 以前の lexer_kit で作った成果物のうち、食い違いのあるものは、読み込みの誤りになる。
    これまでは、誤りにならずに、別のモードに入っていた。
    作り直す必要があることを、`CHANGELOG.md` に書く。
- 収まらない値を、コンパイルの時点で誤りにする。
  keyword の表（`KeywordTable#to_binary`）は、すでにそうしている。
  - コンパイラが命令を作る時点で確かめる値：上位の 10 ビットに書く値（トークンの番号、DFA の表の番号、定数の番号、定義の順）、下位の 14 ビットに書くジャンプ先、24 ビットに書く引数
  - 直列化の時点で確かめる個数と長さ（u16）：定数の数、トークンとモードの名前の数と長さ、表の数、トークンのメタデータの数と JSON の長さ、DFA の状態の数とクラスの数、delimited の設定に書く close と escape の長さ
  - 直列化の時点で確かめる値：DFA の遷移先の状態と受理状態（u16）、ジャンプ表の位置（u24）
  - 上限を、`docs/ir-spec.ja.md`、`docs/ir-spec.md`、`docs/dsl_reference.ja.md` に書く。
    10 ビットと 14 ビットの欄を広げるかは、後で決める（「決めること」）。
- 次のテストを足す。
  期待するトークン列は、経路の比較ではなく、定義から決まる値で書く。
  - 65,535 バイトの定数と 65,536 バイトの定数が、`ConstantPool` の読み戻しで同じバイト列に戻ること。
  - Rust の `decode_program` が、65,536 バイトの定数を持つ版 4 の本体を読め、版 3 の本体を拒むこと。
  - 上の 400 個の literal の定義が、コンパイルでき、正しいトークン列になること。
  - トークンが 1,016 個の定義が正しいトークン列になり、1,017 個の定義がコンパイルの誤りになること。
  - 命令の位置が 16,383 を超える定義が、コンパイルの誤りになること。
  - 定義の順と違う順で参照したモードへ `push` して、参照したモードに入ること。
  - `modes` の名前の並びが `mode_names` と一致しない本体が、Rust と Ruby の両方で、読み込みの誤りになること。
  - 直列化の時点で確かめる値が、範囲に収まらないときに例外になること。
- 段階1と段階2で古くなった記述を直す。
  - `crates/lexer_kit_core/src/safety_test.rs` の冒頭のコメント（消した `deserializer.rs` に触れている）
  - `formal/README.md` の「検証の 3 層」にある Kani の場所（`ext/` のままである）と、「今後の拡張候補」の `deserializer.rs`
  - `docs/rust-intro/06-modules.md` と `docs/rust-intro/README.md` のファイルの一覧（`deserializer.rs` が残っている）
- `crates/lexer_kit_core/Cargo.toml` に `rust-version` を書く。
  `decode_program` が使う `as_chunks` は、Rust 1.88 以降にしかない。

上の作業のほかに、次を直した。
- Ruby の `ConstantPool.from_binary` は、読んだ定数を `add` で加えていたので、同じ内容の定数をまとめていた。
  同じ内容の定数が2つある定数プールでは、後の定数の番号がずれる。
  コンパイラは定数をまとめて加え、まとめない trie も飛び先の位置を含むので、今のコンパイラの出力でこれが起きる例は見つけていない。
  読み込みでは、定数を位置のとおりに保つようにした（Rust の `decode_program` と同じ扱い）。
- Ruby の `IR::Serializer#decode` は、本体の切り詰めと、末尾の余分なバイトを誤りにしなかった。
  どちらも `ArgumentError` にした。
- `examples/blobs/` の2つの LKT1 は、トークンの番号を予約する前に作ったもので、main でもほとんどのトークンが `INVALID` になっていた。
  `examples/languages/` の定義から作り直した（版 4）。
  段階2の比較で「examples の LKT1」の結果が2つの経路で一致したのは、どちらの経路も同じ誤ったトークン列を出したからである。

### 段階3：Nupur への置き換え

次を行った。

- Makiri v0.17.1（54b17ace）の Nupur を `vendor/nupur` に写した。
  - `rakelib/nupur.rake` は、fmspec のものに倣った。
    `nupur:check`、`nupur:upstream`、`nupur:vendor`、`nupur:lint` の task がある。
  - 写しは編集しない。
    変更は Makiri の側で行い、固定するコミットを上げる。
  - ルートの `Cargo.toml` のワークスペースに、写しの2つの crate を加えた。
    Nupur が前提とする lint の設定（`unexpected_cfgs` の `check-cfg`）、`panic = "unwind"`、`clippy.toml` の `large-error-threshold` も足した。
  - `default-members` は `lexer_kit_core` だけにした。
    Nupur は `link-ruby` なしで作られているので、拡張の crate は、リンクの設定を渡す `rake compile` でしかリンクできない。
  - rb-sys を、Makiri と同じ 0.9.130 にした。
    0.9.124 には、Nupur が使う `stable-api` の関数がない。
- `lib.rs` と `fast_stream.rs` を Nupur で書き直した。
  拡張の crate は、rb-sys も magnus も名指ししない。
  - `RustHandle` と `LexStream` は、Nupur の `TypedType` で包む。
    どちらのペイロードも Ruby の値を持たない。
    `LexStream` は入力の String をスロットに持つ。
  - スレッドローカル変数によるプログラムの受け渡しと、`LexStream.create` をなくした。
    `create_rust_stream` が、プログラムを引数で `LexStream` の作成に渡す。
  - 拡張が実行する Ruby のコードは、`lowlevel_each` のブロックだけである。
    `each_rust_native` が、トークンを集め終えてから、Nupur の `yield_values` で3つの値を渡す（段階4）。
    `tokenize` はブロックを使わず、`lex_rust_native` が返す平坦な配列から直接 Token を作る。
  - 引数は String だけを受け付ける。
    magnus は `to_str` で変換していた。
  - 拡張の中の panic は、`LexerKit::InternalError`（`Exception` の子）になる。
- 64 KiB 以上の入力は、`read_bytes` でコピーしてから、GVL を解放して字句解析する。
  それより短い入力は、`with_bytes` でコピーせずに読む。
  文字列をロックする `with_locked_bytes` は、呼び出し側の文字列への変更が `RuntimeError` になるので使わなかった。
- `rake nupur:lint`（Makiri の `nupur_lints`）が通ることを確かめた。
  `with_bytes` に関数をそのまま渡すと、中で呼ぶものを検査できないので誤りになる。
  クロージャを書き、clippy の `redundant_closure` を抑えた。
- CI に次を足した。
  - `lint` のジョブに `nupur:check`。
  - `rust-lint` のジョブ（`rake rust:lint`。自前の crate の rustfmt と clippy）。
  - `nupur` のジョブ（Makiri の固定したコミットを取得して、`nupur:upstream` と `nupur:lint`）。
  計画の初めに挙げた `no_unwind` と `unsafe:boundaries` は、Makiri の task で、fmspec も CI で実行していない。
  `nupur:lint` の検査で足りるかは、Makiri の側の文書で確かめる。
- ソース gem に、`vendor/nupur`、`vendor/nupur.sha256`、ルートの `Cargo.toml` と `Cargo.lock` を入れた。
  `Cargo.lock` もリポジトリに入れた。
  作った gem を、空のディレクトリに入れてビルドし、字句解析できることを確かめた。
- 試験を足した（`spec/native_boundary_spec.rb`）。
  GVL を解放する長さの入力、複数のスレッドからの同時の字句解析、`LexStream` を直接作れないこと、`peek_*` の引数、`InternalError` を確かめる。
  Ruby 4.0.10 と 3.3.14 で、rspec がすべて通る。
- `docs/internals/rust-implementation.ja.md` と `docs/rust-intro/` のコードの抜粋を、Nupur の形に書き直した。

残りは次のとおりである。

- 事前にコンパイルする gem（`native-gem.yml`、`release.yml`）が作れることを、CI で確かめる。
  手元では Docker のデーモンが動いておらず、rb-sys-dock を試せなかった。
  rb-sys-dock のイメージの Rust が 1.95 より古ければ、ビルドできない。

### 段階4：性能の比較

- 段階0の記録と比べる。
- 遅くなった場合は、原因が Nupur の呼び出しの費用か、入力のコピーか、TypedData の参照かを切り分ける。
- 許容する範囲は、この段階の前に決める（「決めること」）。

段階3の直後に、同じ機械で magnus 版と Nupur 版を続けて測った（`benchmark/throughput.rb` の最大の入力）。

| 字句解析器と入力 | API | magnus | Nupur |
|---|---|---|---|
| JSON、50000 項目 | `stream` | 59.1 MB/s | 57.0 MB/s |
| | `tokenize` | 20.3 MB/s | 19.3 MB/s |
| | `lowlevel_each` | 79.7 MB/s | 54.9 MB/s |
| ECMAScript、50000 行 | `stream` | 33.8 MB/s | 31.9 MB/s |
| | `tokenize` | 11.5 MB/s | 10.6 MB/s |
| | `lowlevel_each` | 43.1 MB/s | 30.8 MB/s |

`stream` と `tokenize` は、数%から1割遅い。
`stream` の差は、メソッドを呼ぶたびに `TypedType::check` で型を確かめる費用と考えられるが、まだ切り分けていない。

`lowlevel_each` は約3割遅かった。
JSON の 220,001 トークンの入力で分けて測ると、拡張の側（字句解析と平坦な配列づくり）は 1 トークンあたり約 38 ns で、Ruby の `while` と `yield` が約 40 ns だった。
magnus 版は、C から3つの値を直接 `yield` していた（`rb_yield_values`）。

そこで、Makiri の Nupur に `rb::method::yield_values`（`rb_yield_values2`）を足し、拡張の `each_rust_native` から `yield` するようにした。
`yield_value` と同じ保護された呼び出しで、ブロックの例外、`break`、`throw` は `Err` として戻る。
呼ぶ箇所は lint の `runs_callers_ruby` が報告するので、`allow` に理由を書いた。
トークンを集め終えてから呼ぶので、ブロックの間は何も借りていない。
ブロックの中で字句解析し直すことも、プログラムを読み込み直すことも、試験で確かめた。

残りの差をプロファイラ（macOS の `sample`）で調べると、`nupur::build::uint` がインライン化されておらず、`lowlevel_each` の約4%、`tokenize` の約9%を占めていた。
Makiri の Nupur で、`build::int` と `build::uint` をインライン化し、Bignum を作る経路を `#[cold]` の別の関数に出した。
Fixnum を作るのは、呼び出し元でのビット演算だけになった。

| 字句解析器と入力 | magnus | 平坦な配列と Ruby の `yield` | `yield_values` | Fixnum のインライン化 |
|---|---|---|---|---|
| JSON、50000 項目 | 79.7 MB/s | 54.9 MB/s | 76.0 MB/s | 78.4〜81.9 MB/s |
| ECMAScript、50000 行 | 43.1 MB/s | 30.8 MB/s | 39.5 MB/s | 42.6〜43.9 MB/s |

`stream` は 3〜6% 遅いまま残る。
メソッドを呼ぶたびの、型の確認とトランポリン（panic の捕捉、中断中の脱出の確認）の費用である。
型の確認をインラインの比較にする試作では、誤差の範囲でしか変わらなかった。
これ以上縮めるなら、1トークンあたりのメソッドの呼び出しを減らす API を lexer_kit に足すことになる。

### 段階5：natsuzora での利用

- natsuzora の Rust 実装を、`lexer_kit_core` に依存させる。
- natsuzora の成果物を、`include_bytes!` で埋め込む。
  今の成果物は LKT1 なので、次のどちらかにする（「決めること」）。
  - natsuzora の成果物を LKB1 に切り替える。
  - `lexer_kit_core` で LKT1 も読めるようにする。deflate と base64 の展開が要る。
- `lexer_kit_core` に、LKB1 のコンテナを読む関数を書く（段階2では本体だけを読む）。
- `Program::from_lkb1` で、命令の引数を読み込みの時点で確かめる（ジャンプ先が命令列に収まること、表と定数の番号が範囲に収まること）。
  段階2では、この検査を VM の実行時の検査に任せた。
  VM は、範囲の外の番号に出会うと、字句解析を止めるか、その命令を飛ばして進む。
  このため、壊れた成果物は、誤りにならずに、途中までのトークン列や違うトークン列になることがある。
  Ruby を介さずに成果物を読むこの段階で、読み込みの誤りにする。
  検査は、コンテナから読む `Program::from_lkb1` と、拡張が使う本体からの読み込みの両方に通す。
- `lexer_kit_core` の公開する API を、「目指す構成」の表に合わせて絞る。
  今は、すべてのモジュールが `pub` である。
- natsuzora の差分テストの生成器を使い、手書きの字句解析器と `lexer_kit_core` のトークン列を比べる。
  レンダリングの出力ではなく、トークン列を比べる。
- 手書きの字句解析器は、この計画の後の証明と検査がそろうまで、独立した比較の相手として残す。

この段階では、成果物は今までどおり Ruby で作る。
段階8の後は、natsuzora の Rust 実装が、規則の表から `build.rs` で成果物を作れるようになる。

### 段階6：規則の表

- 規則の表の形式を、文書と JSON Schema で定める。
  正規表現の構文（受け付ける構文と、受け付けない構文）も、ここで定める。
- DSL の `LexerKit.utf8_range` を、規則の表でどう表すかを決める（「決めること」）。
- 規則の表だけで確かめられる上限（トークンの数）を、規則の表の文書に書く。
  コンパイルしないと分からない上限（命令の数、定数の大きさ）は、コンパイラの誤りとして報告する。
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
  - 形式の上限に近い定義も、比べる対象に入れる（65,535 バイトを超える trie、1,016 個のトークン、16,383 に近い数の命令、状態の多い DFA）。
    段階2の比較は、この大きさの定義を含まず、定数の長さの切り捨てを見逃した。
- 差分テストとは別に、定義から決まる期待のトークン列と比べるテストを持つ。
  差分テストは、2つのコンパイラが同じ誤りを持つと、それを検出できない。
  Ruby の構成をそのまま移すので、Ruby のコンパイラの誤りは Rust のコンパイラにも移る。
  段階2の比較も、同じ理由で、トークンの数、命令の位置、モードの番号の問題を検出できなかった。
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
1の意味の定義は、`semantics.ja.md` で計画する。
意味の定義は、文書と fmspec の仕様で書き、Verus の spec 関数はそれに対応させる。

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

- `lexer_kit_core` を crates.io に出すか（段階5の前）。
  natsuzora の Rust の crate を crates.io に出すなら、必要になる。
- Rust の側で、LKB1 の SHA256 を検証するか（段階5の前）。
  検証するなら、SHA256 の実装の crate に依存する。
- natsuzora の成果物を LKB1 に切り替えるか、`lexer_kit_core` で LKT1 も読むか（段階5の前）。
- Ruby の、版 3 の本体の読み込みを、いつまで残すか。
  0.6 以前の lexer_kit で作った成果物を、読めなくする時点を決めることになる。
  `semantics.ja.md` で、次のマイナー版でやめると決めた。
- トークンの数（1,016 個）と命令の位置（16,383）の上限を広げるか。
  広げるには、命令の引数の形を変え、本体の形式の版をもう一度上げる。
  examples と natsuzora の字句解析器は、最大でもトークンが 133 個、命令が 192 個である。
- 規則の表の形式（段階6）。
  規則の表の版をどう上げるか、`utf8_range` をどう表すか、Rust の builder API をどこまで用意するか。
- Ruby の `Format::LKB1`、`Format::LKT1`、`IR::Serializer` を残すか（段階8）。
  Rust に一本化すれば、成果物を読み書きする実装は1つになる。
  ただし、Ruby の側でメタデータを読む機能（`lexer_kit` の CLI など）をどうするかを決める必要がある。
- 段階4で許容する性能の範囲。
  段階8では、コンパイルの速さも比べる。
