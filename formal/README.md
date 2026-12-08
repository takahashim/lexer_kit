# LexerKit 形式仕様 (Formal Specifications)

字句解析の意味は `docs/semantics.ja.md` が定める。
ここには、その意味と実装を機械で照らし合わせるための仕様を置く。

- `fmspec/`：意味の定義そのものを fmspec で書いた仕様と、実装との照合。
- `tla/`：VM の部品（モードスタック、最長一致、区切りの探索など）を [TLA+](https://lamport.azurewebsites.net/tla/tla.html) で写したモデル。[TLC モデル検査器](https://github.com/tlaplus/tlaplus) で不変条件を網羅的に検証する。
- Kani の証明（`crates/lexer_kit_core/` の `#[cfg(kani)]`）：実コードの関数単位の正しさとメモリ安全性。

それぞれが何を検証し、何を前提にしているかは、`docs/ir-spec.ja.md` の「検証している範囲」にまとめてある。

## 実行方法

```bash
rake formal              # 全仕様を検査
./formal/tla/check.sh    # 同上 (Rake を介さず直接)
./formal/tla/check.sh ModeStack   # 個別に検査
```

`java` が必要。`tla2tools.jar` は初回実行時に自動ダウンロードする
(`TLA_TOOLS_JAR` 環境変数でパスを上書き可能)。

## fmspec の仕様

`fmspec/lexing.rb` は、字句解析の意味（`docs/semantics.ja.md` の第1部）を fmspec で書いた仕様である。
TLA+ のモデルが VM の部品を写すのに対して、こちらは意味の定義そのものを書く。

```bash
FMSPEC_PATH=/path/to/fmspec rake formal:fmspec
```

`FMSPEC_PATH` には、拡張をコンパイルした fmspec の作業コピーを指定する。
`fmspec/definitions.rb` の各定義について、長さ4以下のすべての入力で、次のことを検査する。

- 決定性：選ばれる候補は高々1つである。
- 全域性：行き止まりがなく、トークンは1バイト以上で、位置の順に並び、重ならない。
- skip の規則の名前のトークンを出さず、stack の先頭は default のままである。
- 閉じていない scan_until は、入力の終わりでだけ起きる。
- 定義ごとに書いた入力の例で、lex の結果が例のとおりになる。

`fmspec/conformance.rb` は、この仕様と LexerKit の `stream` を照合する。

```bash
FMSPEC_PATH=/path/to/fmspec rake formal:conformance
```

各定義から DSL の定義を作ってコンパイルし、仕様の到達可能な状態と入力の組をすべて覆う操作列で、トークンの列、終わったときのモードの列、閉じていない scan_until を比べる。
実装と違うことが分かった定義には、`definitions.rb` で `known` の印を付ける（`docs/semantics.ja.md` の10節）。
今は印の付いた定義はなく、8つの定義のすべてで実装と一致する。
`VERBOSE=1` を付けると、印の付いた定義の不一致の例を表示する。

CI の `fmspec` のジョブが、固定した fmspec のコミットで、どちらのタスクも実行する。
どちらのタスクも、`ONLY=keywords,modes` のように定義の名前を並べると、その定義だけを調べる。

## 仕様一覧

### `tla/ModeStack.tla` — モードスタック安全性

`PUSH_MODE` / `POP_MODE` のモデル。`mode_stack` (固定長 `[u16; 64]` 配列) と
`mode_sp` (スタックポインタ) の操作を形式化する。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_push_mode` / `op_pop_mode`
- `crates/lexer_kit_core/src/types.rs` の `VmState`
- `docs/ir-spec.ja.md` §6.3

検証する不変条件 (`Safety`):
- **StackConsistency**: 論理スタック長 = `mode_sp`。破れると `mode_stack[mode_sp]`
  の境界外アクセス (UB) を意味する。
- **NoUnderflow**: 空スタックでの `POP` は `mode_sp` を負にしない (u8 の wrap も防ぐ)。
- **BoundedDepth**: `mode_sp` は上限を超えない。上限到達時の `PUSH` は UB ではなく
  明示的 HALT (overflow エラー) になる。

### `tla/LongestMatch.tla` — 最長一致 (maximal munch) 規則

`CLEAR_BEST` → `SET_MATCH`* → `COMMIT_BEST` による 1 トークン分の候補選択のモデル。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_set_match` / `op_clear_best` / `op_commit_best`
- `crates/lexer_kit_core/src/types.rs` の `VmState::update_best_if_better`
- `docs/ir-spec.ja.md` §6.2

検証する不変条件 (`Correctness`):
- **CommitCorrect**: コミット時に確定する候補は、参照仕様 (「最長マッチ、同長なら
  定義順 `order` 最小」) と完全に一致する。TLC は候補を評価する全順序を網羅し、
  VM の逐次的な best 更新が評価順に依存しないことも同時に確認する。

### `tla/TokenSpans.tla` — トークン被覆の非重複性

`MARK` / `EMIT` / `EMIT_SKIP` による、発行トークンのバイト範囲 (span) のモデル。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_emit` / `op_emit_skip`
  (`start = mark; length = pos - mark; mark = pos`)、`reset_pos_to_mark` /
  `op_commit_best` (`pos` は `mark` 以上にしか動かない)
- `crates/lexer_kit_core/src/vm.rs` の `lex` (`length > 0` フィルタ)
- `docs/ir-spec.ja.md` §6.2

検証する不変条件 (`Safety`):
- **MarkLePos**: `mark <= pos`。破れると `length = pos - mark` が usize アンダーフロー。
- **InBounds**: 発行 span は入力境界 `[0, InputLen]` 内。
- **PositiveLength**: ユーザーに渡る span は長さ > 0 (`vm.rs` の filter の帰結)。
- **NonOverlapping**: 隣接 span は重複せず位置順に単調増加
  (`mark' = pos` かつ `pos` 単調非減少の帰結。skip があると隙間は空きうる)。

### `tla/Progress.tla` — 停止性 (termination)

ゼロ進捗検出による停止性のモデル。0 バイトしか進まないトークンの無限発行を
`check_zero_progress` が防ぐことを、時相性質で検査する。
意味の定義では、1歩ごとに pos が1以上進む（`docs/semantics.ja.md` の5節）。
したがって、`compile` で作ったプログラムでこのガードが働けば実装の誤りであり、
ガードは壊れたプログラムや読み込んだ本体に対する保護として働く。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `check_zero_progress`
  (`pos == last_emit_pos` で `zero_progress_count++`、上限到達で HALT)
- `crates/lexer_kit_core/src/types.rs` の `MAX_ZERO_PROGRESS_TOKENS`
- `docs/ir-spec.ja.md` §6.2

検証する性質:
- **Safety / ZpcBounded**: `zero_progress_count` は上限を超えない (超える前に HALT)。
- **Termination** (`<>halted`): いかなる実行も必ず HALT に到達する = 無限ループしない。
  弱公平性 (`WF`) の下で検査する (何もしない無限スタッタで停止性を偽装しないため)。

### `tla/KeywordLookup.tla` — キーワード解決の正しさ

`KEYWORD_LOOKUP` と後続 `EMIT` による pending token の解決・消費のモデル。
1つのキーワード表の動作を写す。keyword をモードごとに分け、規則が文字列全体に一致する
keyword だけを表に入れるのはコンパイラ (`compiler.rb` の `keywords_of`) で、このモデルの
外にある。そちらは `EndToEnd` と、fmspec の照合が検査する。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_keyword_lookup`
  (予約語表に一致すれば `entry.token_id`、無ければ `base_token_id`、先勝ち)、
  `op_emit` / `op_emit_and_jump` (`has_pending ? pending : arg`、発行で pending 消費)、
  `op_emit_skip` / `op_emit_skip_and_jump` / `op_mark` (pending を捨てる)
- `docs/ir-spec.ja.md` §6.2

検証する不変条件 (`Correctness`):
- **PendingConsistent**: pending が有効な間、その id はマッチ文字列の参照解決
  (予約語ならその token、非予約語なら base=IDENT) と常に一致する。
- **EmitCorrect**: pending 経由で発行されたトークンは必ず参照解決の結果である。
- **NoStalePending**: EMIT は、読み飛ばした token や捨てた試行の pending を使わない。
  補助変数 `stale` で、pending を残したまま token が終わったことを記録して検査する。

### `tla/ModeEmit.tla` — 複数モード x EMIT の相互作用

`PUSH_MODE` / `POP_MODE` / `EMIT` を任意に interleave させたモデル。文字列モードの
ような入れ子レキシングの健全性を検査する。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_push_mode` / `op_pop_mode` / `op_emit`
- `docs/ir-spec.ja.md` §6.3

検証する不変条件 (`Safety`):
- **StackConsistency / BoundedDepth**: EMIT を interleave してもスタック整合性・
  深さ上限が保たれる (EMIT が mode 状態を壊さない)。
- **EmptyIsDefault**: スタックが空なら現モードは必ず default に戻っている。
- **BottomIsDefault**: スタックの最下層は常に default (最初の PUSH は必ず default から)。
- **EmitInValidMode**: 全トークンは有効なモードで発行されている。

### `tla/DfaRun.tla` — DFA 実行の決定性・最長一致

`DfaTable::run` の逐次ループ (状態遷移しながら `last_accept` を追跡) のモデル。
`run` は長さ0の一致も返す。長さ0の一致を候補にしない規則（`docs/semantics.ja.md` の4.1節）は、
呼び出し側の `op_dfa_run_if_match` と `op_set_match` にあり、このモデルの外にある。
検査対象は正規表現 `a|abc` の DFA (中間状態 "ab" は非受理)。

対応実装:
- `crates/lexer_kit_core/src/dfa.rs` の `DfaTable::run`
- `docs/ir-spec.ja.md` §6.2 (DFA_RUN)

検証する不変条件 (`Correctness`):
- **StateCorrect** (決定性): 逐次追跡した現状態は、遷移関数を宣言的に畳み込んだ
  状態と常に一致する。遷移 `Delta` を関数で表現していること自体が決定性を保証。
- **LongestMatch** (最長一致): 逐次追跡した `last_accept` は、独立に定義した
  「最長受理接頭辞」と常に一致する。`a|abc` DFA で `abx` の最長受理が `a`(長さ1) に
  戻ること、dead 打ち切り時に `last_accept` を失わないことも網羅検査する。

### `tla/ScanUntil.tla` — 区切りの探索の正しさ

`scan_until` / `scan_until_escape` の逐次アルゴリズムのモデル。
参照仕様は、`docs/semantics.ja.md` の4.4節の scan をそのまま写したものである。

対応実装:
- `crates/lexer_kit_core/src/dfa.rs` の `scan_until` / `scan_until_escape`
- `crates/lexer_kit_core/src/opcodes.rs` の `scan_until_end`（`SCAN_UNTIL_MATCH` / `SCAN_UNTIL_UNCLOSED`）と、
  `op_scan_until` / `op_scan_until_escape`（delimited のモード）

close と escape の組を、次の形でまとめて検査する。
- escape なし、単バイトと複数バイトの close
- close で終わる escape（`\"` 形）。close が重なる組（close `aa`、escape `baa`）を含む
- close で始まる escape（`{[{]}` 形）、複数バイトの close
- close で始まり close で終わる escape（`''` 形）。close が重なる組を含む

検証する不変条件 (`Correctness`):
- **ScanCorrect**: どの組でも、実装のアルゴリズムは4.4節の scan と全入力で一致する。
- **InBounds**: 見つかった位置は入力の中にあり、そこに close がある。

以前は「最初の、エスケープでない close」を参照仕様にしていた。
これは close が重なると4.4節と違う（scan はエスケープを飛ばした先から探す）。
単バイトの close と重ならない escape だけを検査していたので、違いが現れなかった。
以前の `ScanEscapeCase1.tla` は、このモデルにまとめた。

### `tla/TrieRun.tla` — trie マッチの最長一致・先勝ち

`trie::run` の逐次 best 追跡のモデル。trie を literal 集合で表現し、ノード＝全接頭辞、
エッジの有無＝「次の接頭辞が存在するか」で表す。検査対象は literal `a` / `abc`
(中間 `ab` は非終端)。

対応実装:
- `crates/lexer_kit_core/src/trie.rs` の `trie::run`
- `crates/lexer_kit_core/src/opcodes.rs` の `op_literal_trie_run` / `op_literal_trie_commit`
- `docs/ir-spec.ja.md` §6.2 (LITERAL_TRIE_RUN)

検証する不変条件 (`Correctness`):
- **TrieCorrect**: 逐次 best 追跡 (長い/同長なら order 小で更新) が、独立に定義した
  「入力の最長 literal 接頭辞」と長さ・order・action すべてで一致する。`abx` が `ab` で
  行き止まり最長 literal が `a` に戻ることも網羅。

### `tla/SwitchByte.tla` — SWITCH_BYTE ディスパッチの健全性

`op_switch_byte` のジャンプ表引きのモデル。ジャンプ表は不正なシリアライズデータ由来の
任意オフセットを含みうる (表中 byte 2 を範囲外 99 として模す)。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_switch_byte` / `validate_jump`
- `crates/lexer_kit_core/src/types.rs` の `JumpTable`
- `docs/ir-spec.ja.md` §6.2 (SWITCH_BYTE)

検証する不変条件 (`Safety`):
- **DispatchSound**: ディスパッチ後、`ip` は常に有効な命令位置を指すか HALT している。
  `validate_jump` のガードにより、不正な表を与えても境界外ジャンプ (UB) が生じない。

### `tla/CommitBest.tla` — CLEAR_BEST/SET_MATCH/COMMIT_BEST 命令列

候補選択の命令列 `CLEAR_BEST → SET_MATCH* → COMMIT_BEST` の逐次実行のモデル。
`LongestMatch.tla` (候補選択の抽象化) の一段実装寄りの版で、pos 確定とジャンプ検証を含む。

対応実装:
- `crates/lexer_kit_core/src/opcodes.rs` の `op_clear_best` / `op_set_match` /
  `op_commit_best`、`VmState::update_best_if_better`
- `docs/ir-spec.ja.md` §6.2

検証する不変条件 (`Correctness`):
- **CommitCorrect**: プログラム順の逐次 SET_MATCH で確定した best が参照仕様
  (最長・同長なら order 最小) と一致し、`pos = mark + best_len`・`ip = best_ip` に確定。
- **NoMatchCommit**: マッチ無しなら pos 不変で default_ip へジャンプ。
- **JumpValid**: 確定時 `ip` は常に有効な命令位置 (境界外ジャンプしない)。

### `tla/EndToEnd.tla` — 複数機構統合のトークン列の正しさ

これまでの仕様は各機構 (モードスタック / 最長一致 / キーワード解決 / trie / skip /
被覆) を単一の関心で分離検証してきた。本仕様はそれらを 1 つの規則駆動字句解析器に
統合し、機構どうしの相互作用の下でトークン列全体が正しいことを検査する。

検査対象の字句解析器 (order = 定義順):
- DEFAULT: `LIT_AA`(literal "aa") / `WORD`([ab]+, "ab"→KW) / `OPEN`("<"→push STR) /
  `SPACE`("s"→skip)
- STR: `CONTENT`([ab]+) / `OPEN`("<"→push STR, 入れ子) / `CLOSE`(">"→pop) / `SPACE`
- どの規則もマッチしない文字は `INVALID`(1) を発行 (フォールバック)

拡充点 (単純な旧版からの強化):
- **ネストしたモード**: `<`/`>` で両モードから開閉でき、モードスタックが深さ 2 以上に
  なる真の入れ子を検査。
- **literal と run の衝突 (trie 相当)**: literal "aa" と WORD [ab]+ が同じ長さ 2 で衝突し、
  一般の最長一致 (同長なら定義順 order 最小) で `aa`→LIT に解決されることを検査。

対応実装: `crates/lexer_kit_core/` 全体 (VM 実行ループ + モード + 最長一致 +
LITERAL_TRIE_RUN + KEYWORD_LOOKUP + EMIT/EMIT_SKIP + PUSH/POP_MODE)、`docs/ir-spec.ja.md`

構成 (2 面から検証):
- **逐次ステッパ** (VM 相当の状態機械): 全入力を初期状態として網羅し、規則エンジン
  `Effect` を使って 1 トークンずつ pos/mode/stack/emitted を更新する。
- **参照トークナイザ** (純粋再帰): 同じ `Effect` を使う純粋再帰の ground truth。

検証する不変条件 (`Correctness`):
- **StreamCorrect** (差分検査): 入力消費後、ステッパの生成列が参照トークナイザと一致。
  pos/mode/stack の threading (状態管理) の正しさを保証。
- **Coverage**: トークン span は境界内・長さ正・重複なし・位置順。
- **ModeWellFormed**: モードのネストが深さ 2 以上でも well-formed (最下層 = DEFAULT)。
- **KeywordCorrect**: 全トークン列でキーワード解決が正しい。
- **LongestMatch**: literal 衝突を含め、発行トークンの位置でどの規則もそれより長く
  マッチしない (最長一致 + trie 衝突の長さ解決)。
- **CollisionResolved**: 同長衝突が定義順で解決 (本文 "aa" は WORD でなく LIT)。

役割分担: 絶対不変条件 (Coverage/ModeWellFormed/KeywordCorrect/LongestMatch/
CollisionResolved) が規則エンジンの意味を独立に保証し、StreamCorrect がステッパの
状態管理を保証する。変異注入で各観点が独立に機能することを確認済み:
tie-break を後勝ちに→`CollisionResolved`、push がモードを積まない→`ModeWellFormed`、
最短一致→`LongestMatch`、ステッパのみ stack 更新漏れ→`StreamCorrect`。
(注: ステッパと参照は `Effect` を共有するため、`Effect` 自体の意味バグは差分検査では
なく絶対不変条件が捕捉する — この分担を意図的に設計している。)

## 保守方針 (ドリフト対策)

TLA+ 仕様は実装の**抽象モデル**であり、実装との対応は自動保証されない (refinement
gap)。実装を変更したのに仕様を更新しないと、仕様が緑のまま現実と乖離する
(意味ドリフト)。これを防ぐため、検証を 3 層に分け、変更時に見直す対応表を定める。

### 検証の 3 層

| 層 | 何を検証するか | ドリフト gap |
|----|----------------|--------------|
| **TLA+ / TLC** (`formal/tla/`) | 抽象モデルの論理的正しさ (多ステップ・時相・統合) | あり — 手動同期が必要 |
| **Kani** (`#[cfg(kani)]` in `crates/lexer_kit_core/`) | **実コード**の関数単位の正しさ・メモリ安全性 | **なし** — コードを変えれば自動で再検証 |
| **コンフォーマンステスト** (`spec/formal_conformance_spec.rb`) | 仕様の具体例を**実パイプライン**で再現 | 実行時に検出 |

Kani が届く関数はドリフト gap がない (実コードを直接検証)。TLA+ のみの仕様
(下表の「Kani」欄が空) が最もドリフトしやすいので、変更時は必ず対応仕様を見直す。

### 実装 → 見直すべき仕様の対応表

| 実装 (`crates/lexer_kit_core/src/`) | TLA+ 仕様 | Kani ハーネス |
|----------------------------------|-----------|---------------|
| `opcodes.rs` `op_push_mode`/`op_pop_mode` | `ModeStack`, `ModeEmit`, `EndToEnd` | `push_mode_*`/`pop_mode_*` |
| `types.rs` `update_best_if_better`, `opcodes.rs` `op_commit_best`/`op_set_match` | `LongestMatch`, `CommitBest` | `update_best_*`, `commit_best_*` |
| `dfa.rs` `scan_until`/`scan_until_escape` | `ScanUntil` | `scan_until_*` |
| `opcodes.rs` `scan_until_end`/`op_scan_until_match`/`op_scan_until_unclosed` | — (区切りの探索は `ScanUntil`) | — (`scan_until_escape` を通じて `scan_until_*`) |
| `opcodes.rs` `op_dfa_run_if_match`/`op_set_match` (長さ0の一致を候補にしない) | — | — |
| `dfa.rs` `DfaTable::run` | `DfaRun` | `dfa_run_is_memory_safe` (安全性のみ) |
| `trie.rs` `run` | `TrieRun` | `run_is_memory_safe` (安全性のみ) |
| `opcodes.rs` `op_switch_byte`/`validate_jump` | `SwitchByte` | `switch_byte_*` |
| `opcodes.rs` `op_keyword_lookup` | `KeywordLookup`, `EndToEnd` | `keyword_lookup_*` |
| `opcodes.rs` `op_emit`/`op_emit_skip` | `TokenSpans`, `EndToEnd` | `emit_span_*` |
| `opcodes.rs` `check_zero_progress` | `Progress` | — (多ステップのため TLA+ のみ) |
| `vm.rs` `step`/`lex` (実行ループ全体、終わりのモードの列と閉じていない scan_until) | `Progress`, `ModeEmit`, `EndToEnd` | — (統合のため TLA+ のみ) |

- **DFA/trie の機能的最長一致**は TLA+ (`DfaRun`/`TrieRun`) が担保し、Kani はメモリ安全性のみ。
- Kani 欄が「—」または「安全性のみ」の行は、機能面のドリフトを TLA+ 側でしか検出できない。
  該当実装を変えたら対応 `.tla` の不変条件を必ず見直すこと。
- 実行時の裏付けとして `spec/formal_conformance_spec.rb` が `EndToEnd.tla` の具体例を
  実パイプラインで検証する (実装がドリフトすれば RSpec が落ちる)。
- Kani 欄と TLA+ 欄がどちらも「—」の行（scan_until の命令、長さ0の一致の除外、終わりの状態）は、
  fmspec の照合（`rake formal:conformance`）と RSpec、Rust の単体テストが検査する。

## 設計上の注意

- 上限定数 (`MaxDepth`=64, `MaxZero`=100, `InputLen`) は実装では大きいが、状態爆発を
  避けるため cfg では小さい値を使う。境界・停止ロジックは上限の絶対値に依存しない
  ため、小さい値での網羅検査で十分。
- これらは実装を「証明」するものではなく、**実装が満たすべき仕様を機械可読な形で
  固定し、仕様レベルの反例を自動探索する**ためのもの。実装との対応は
  コメントで明示している。実装を変更したら対応する仕様も見直すこと。
- TLA+ 仕様がバグを検出できることは、ガードを外した変異版で反例が出ることを
  確認して検証済み:
  - `ModeStack`: `POP` のアンダーフローガードを外すと `mode_sp = -1` の反例。
  - `Progress`: ゼロ進捗の HALT を外すと `zero_progress_count` が上限を超え無限ループ
    (安全性・停止性の違反) を検出。
  - `KeywordLookup`: 解決を常に base にすると予約語が誤って IDENT 発行され違反を検出。
    `EMIT_SKIP` と `MARK` が pending を捨てないようにすると `NoStalePending` の違反を検出。
  - `ModeEmit`: EMIT が `mode_sp` を書き換えるとスタック整合性違反を検出。
  - `DfaRun`: `last_accept` 更新を off-by-one (`Len+1`→`Len`) にすると最長一致違反を検出。
  - `ScanUntil`: 参照仕様を「最初の、エスケープでない close」に戻すと、close が重なる組で違反を検出。
    close で終わる escape で、close ではなく escape の長さだけ飛ばすと違反を検出。
    escape の2つの形を調べる順を入れ替えても、検査した組（長さ8まで）では反例が出ない。
    4.4節はこの順を定めているが、結果が順によらない可能性がある（証明はしていない）。
  - `TrieRun`: best 更新を「より長い」から「より短い」に反転すると最長一致違反を検出。
  - `SwitchByte`: validate_jump ガードを外すと境界外 ip が生じ `DispatchSound` 違反。
  - `CommitBest`: tie-break を後勝ちに / pos 確定漏れで `CommitCorrect` 違反。
  - `EndToEnd`: tie-break を後勝ちに→`CollisionResolved`、push がモードを積まない→
    `ModeWellFormed`、最短一致→`LongestMatch`、キーワード解決の無視→`KeywordCorrect`、
    ステッパのみ stack 更新漏れ→`StreamCorrect`。

## 今後の拡張候補

- シリアライズ round-trip (compile→serialize→deserialize=id。proptest 側が適切な場合あり)。
- `format.rs` (`decode_program`) の不正データに対する頑健性の証明 (今は単体テストで切り詰めと 1 バイトの破損だけを試している。Kani や fuzzing が適切)。
- `EndToEnd` の拡充: ネストした文字列モード (STR 内での再 push)、trie マッチ経路、
  複数バイト literal との衝突など、より多くの機構を 1 つの字句解析器に統合する。
