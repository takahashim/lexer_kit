# VM実行仕様

このドキュメントでは、LexerKitのVM（仮想マシン）がIRをどのように実行するかを説明します。

## 概要

LexerKit VMは、コンパイル済みのバイトコードを解釈実行し、入力文字列をトークン列に変換します。

```mermaid
flowchart LR
    subgraph 入力
        A[入力文字列]
        B[CompiledProgram]
    end

    subgraph VM
        C[VMステート]
        D[命令実行ループ]
    end

    subgraph 出力
        E["トークン列<br/>(token_id, start, len)"]
    end

    A --> C
    B --> D
    C <--> D
    D --> E
```

#### 関連ファイル
- `crates/lexer_kit_core/src/vm.rs` - 実行ループ（`step`、`collect_tokens`）
- `crates/lexer_kit_core/src/opcodes.rs` - オペコードの定義と実装
- `crates/lexer_kit_core/src/dfa.rs` - DFA実行、デリミタ探索、リテラル照合
- `crates/lexer_kit_core/src/trie.rs` - リテラルTrieの実行
- `crates/lexer_kit_core/src/types.rs` - `VmState` とプログラムの型

オペコードの一覧（値と引数）は [opcodes.ja.md](../opcodes.ja.md) にあります。

## 1. VMステート

### 構造

`crates/lexer_kit_core/src/types.rs` の `VmState` です。

```rust
pub struct VmState<'a> {
    pub prog: &'a CompiledProgram, // 復号済みプログラム
    pub bytes: &'a [u8],           // 入力バイト列
    pub pos: usize,                // 現在位置
    pub mark: usize,               // マーク位置（トークン開始位置）

    // マッチング状態
    pub last_match_len: usize,     // 直前のマッチ長
    pub last_match_order: u16,     // 直前マッチの定義順序
    pub last_match_ip: u32,        // 直前マッチ時のジャンプ先
    pub best_match_len: usize,     // 最良マッチ長
    pub best_match_order: u16,     // 最良マッチの定義順序
    pub best_match_ip: u32,        // 最良マッチ時のジャンプ先

    pub ip: u32,                   // 命令ポインタ

    // モードスタック
    pub mode: u16,
    pub mode_stack: [u16; MAX_MODE_STACK], // MAX_MODE_STACK = 64
    pub mode_sp: u8,

    pub failed: bool,              // 直前のマッチ結果
    pub pending_token_id: u16,     // KEYWORD_LOOKUPの結果
    pub has_pending_token: bool,   // pending_token_idの有効フラグ

    // 進まないループの検出
    pub last_emit_pos: usize,
    pub zero_progress_count: u16,

    pub error: Option<&'static str>, // 実行時エラー
}
```

実行は `default` モード（モード0）の開始オフセットから始まります。

### 状態遷移図

```mermaid
stateDiagram-v2
    [*] --> Running: VmState::new()
    Running --> Running: 命令実行
    Running --> Emitted: EMIT系
    Emitted --> Running: 次のstep()
    Running --> Halted: HALT
    Running --> Error: 制限超過、不正な命令
    Halted --> [*]
    Error --> [*]
```

## 2. 実行モデル

### 命令実行ループ

`vm::step` は、トークンを1つ出力するか停止するまで命令を実行します。
`vm::collect_tokens` は `step` を繰り返し、入力全体のトークンを集めます。
Ruby拡張の入口（`tokenize`、`lowlevel_each`、`stream`）は、どれも `collect_tokens` で全トークンを集めてからRubyに渡します。

```mermaid
flowchart TB
    A[開始] --> B{ip < 命令数?}
    B -->|No| K[終了]
    B -->|Yes| C{ステップ数 > 10,000?}
    C -->|Yes| E[エラー]
    C -->|No| D{HALT?}
    D -->|Yes| K
    D -->|No| F[命令実行]
    F --> G{結果}
    G -->|Emit| H[トークン出力]
    H --> B
    G -->|Halt| E
    G -->|Continue| B
```

`collect_tokens` は、長さ0のトークンと、予約済みのトークンID（0と2〜7）のトークンを結果に含めません。
有効なトークンIDは `INVALID`（1）とユーザー定義のトークン（8以上）です。

### 停止条件

正常な終了は `HALT` の実行です。
命令列の末尾を越えた場合も、エラーなしで終了します。
コンパイラは各モードのEOF分岐と命令列の末尾に `HALT` を置きます。

次の場合はエラーで停止します。
`collect_tokens` は `Err` を返し、Ruby側では `LexerKit::VMError` になります。
このときトークンは1つも返りません。

1. 入力を消費せずに10,000命令（`MAX_STEPS_PER_TOKEN`）を実行した
2. 同じ位置で終わるトークン（スキップを含む）が100個（`MAX_ZERO_PROGRESS_TOKENS`）続いた
3. `PUSH_MODE` でモードスタックの深さが64（`MAX_MODE_STACK`）を超えた
4. 未知のオペコードを実行した
5. ジャンプ先が命令列の範囲外だった

1のステップ数は `mark` が動くたび（入力を消費してトークンを確定するたび）に0に戻ります。
そのため、スキップするトークンが長く続いても途中で打ち切られません。

## 3. オペコードセマンティクス

以下の擬似コードで、`ip = ip + 1` と書いていない分岐命令はジャンプ先を検証します。
ジャンプ先が範囲外ならエラーで停止します。

### パック引数

`DFA_RUN_IF_MATCH`、`MATCH_LITERAL_OR_JUMP`、`EMIT_AND_JUMP`、`SET_MATCH`、`LITERAL_TRIE_COMMIT` は、24ビットの引数に2つの値を詰めます。

```
arg = (upper << 14) | lower
  upper: 上位10ビット（0〜1023）
  lower: 下位14ビット（0〜16383）
```

### 位置制御

#### MARK

現在位置をマークとして記録します。
トークンの開始位置になります。
保留中のキーワード結果も捨てます。

```
MARK
  mark = pos
  has_pending_token = false
  ip = ip + 1
```

### マッチング

#### MATCH_LITERAL (arg: const_id)

定数プールのリテラルと比較し、一致すれば進めます。

```
MATCH_LITERAL const_id
  literal = constant_pool[const_id]
  if input[pos..] starts with literal:
    pos = pos + literal.length
    last_match_len = literal.length
    failed = false
  else:
    last_match_len = 0
    failed = true
  ip = ip + 1
```

#### MATCH_LITERAL_OR_JUMP (arg: packed)

単一候補のリテラルトークン用の命令です。
引数は `(const_id << 14) | fail_target` です。

```
MATCH_LITERAL_OR_JUMP packed
  const_id = packed >> 14
  fail_target = packed & 0x3FFF
  if input[pos..] starts with constant_pool[const_id]:
    pos = pos + literal.length
    last_match_len = literal.length
    ip = ip + 1
  else:
    last_match_len = 0
    ip = fail_target
```

#### MATCH_RANGE (arg: packed)

バイト範囲にマッチするか確認します。
引数は `(low << 8) | high` 形式です。

```
MATCH_RANGE packed
  low = (packed >> 8) & 0xFF
  high = packed & 0xFF
  if pos < len && low <= input[pos] <= high:
    pos = pos + 1
    last_match_len = 1
    failed = false
  else:
    last_match_len = 0
    failed = true
  ip = ip + 1
```

#### DFA_RUN (arg: dfa_id)

DFAを実行し、最長マッチを探します。

```
DFA_RUN dfa_id
  match = run_dfa(dfa_tables[dfa_id], input[pos..])
  if match:
    pos = pos + match.length
    last_match_len = match.length
    failed = false
  else:
    last_match_len = 0
    failed = true
  ip = ip + 1
```

開始状態が受理状態なら、長さ0のマッチも成功として扱います。

#### DFA_RUN_IF_MATCH (arg: packed)

単一候補の正規表現トークン用の命令です。
失敗時のジャンプ先が引数に埋め込まれているため、別の分岐命令を必要としません。

引数エンコーディング: `(dfa_id << 14) | fail_target`
- dfa_id (10bit): DFAテーブルID
- fail_target (14bit): 失敗時のジャンプ先オフセット

```
DFA_RUN_IF_MATCH packed
  dfa_id = packed >> 14
  fail_target = packed & 0x3FFF
  match = run_dfa(dfa_tables[dfa_id], input[pos..])
  if match:                # 長さ0のマッチを含む
    pos = pos + match.length
    last_match_len = match.length
    ip = ip + 1            # 次の命令へ
  else:
    last_match_len = 0
    ip = fail_target       # 失敗時は直接ジャンプ
```

```mermaid
flowchart TB
    A[開始] --> B[state = 1]
    B --> B2{accept_tokens#91;1#93; != NONE?}
    B2 -->|Yes| B3[last_accept = 0]
    B2 -->|No| C
    B3 --> C{入力の終端?}
    C -->|Yes| H[終了]
    C -->|No| D[byte = input#91;pos#93;]
    D --> E[class = byte_class#91;byte#93;]
    E --> F[state = transitions#91;state × class_count + class#93;]
    F --> G{state == DEAD?}
    G -->|Yes| H
    G -->|No| I{accept_tokens#91;state#93; != NONE?}
    I -->|Yes| J[last_accept = 読んだバイト数]
    I -->|No| K[次のバイトへ]
    J --> K
    K --> C
    H --> L[return last_accept]
```

#### LITERAL_TRIE_RUN (arg: const_id)

Trieを実行し、最長マッチするリテラルを探します。
マッチすれば最良マッチを更新し、最後に位置をマークに戻します。

```
LITERAL_TRIE_RUN const_id
  result = run_trie(constant_pool[const_id], input[pos..])
  if result:
    last_match_len = result.length
    last_match_order = result.order
    last_match_ip = result.action_ip
    update_best_if_better()
  else:
    last_match_len = 0
  pos = mark
  ip = ip + 1
```

### 最良マッチ

複数の候補があるときは、最長一致と定義順序で1つを選びます。
最良マッチの更新は、長さが長いか、同じ長さで定義順序が小さいときに行います。

```
update_best_if_better():
  if last_match_len > best_match_len ||
     (last_match_len == best_match_len && last_match_order < best_match_order):
    best_match_len = last_match_len
    best_match_order = last_match_order
    best_match_ip = last_match_ip
```

#### CLEAR_BEST

最良マッチ状態をリセットします。

```
CLEAR_BEST
  best_match_len = 0
  best_match_order = 0xFFFF
  best_match_ip = 0
  ip = ip + 1
```

#### SET_MATCH (arg: packed)

直前の `DFA_RUN` の結果に定義順序とアクションIPを付け、最良マッチを更新します。
引数は `(order << 14) | action_ip` です。
最後に位置をマークに戻し、次の候補を試せるようにします。

```
SET_MATCH packed
  last_match_order = packed >> 14
  last_match_ip = packed & 0x3FFF
  if last_match_len > 0:
    update_best_if_better()
  pos = mark
  ip = ip + 1
```

#### COMMIT_BEST (arg: default_ip)

最良マッチを確定し、対応するアクションにジャンプします。

```
COMMIT_BEST default_ip
  if best_match_len > 0:
    pos = mark + best_match_len
    ip = best_match_ip
  else:
    ip = default_ip  # デフォルト（エラー処理）
```

#### LITERAL_TRIE_COMMIT (arg: packed)

リテラルだけが候補のときに使う命令です。
`CLEAR_BEST`、`LITERAL_TRIE_RUN`、`COMMIT_BEST` を1命令で行います。
引数は `(const_id << 14) | fail_target` です。

```
LITERAL_TRIE_COMMIT packed
  const_id = packed >> 14
  fail_target = packed & 0x3FFF
  clear_best()
  result = run_trie(constant_pool[const_id], input[pos..])
  if result:
    best_match_len = result.length
    best_match_order = result.order
    best_match_ip = result.action_ip
  if best_match_len > 0:
    pos = mark + best_match_len
    ip = best_match_ip
  else:
    ip = fail_target
```

### 分岐

#### JUMP (arg: target)

無条件ジャンプ。

```
JUMP target
  ip = target
```

#### JUMP_IF_EOF (arg: target)

EOFならジャンプ。

```
JUMP_IF_EOF target
  if pos >= len:
    ip = target
  else:
    ip = ip + 1
```

#### SWITCH_BYTE (arg: table_id)

現在のバイトに基づいてジャンプテーブルを参照します。

```
SWITCH_BYTE table_id
  table = jump_tables[table_id]
  if pos < len:
    ip = table.lookup[input[pos]]  # O(1)ルックアップ
  else:
    ip = table.default_offset
```

```mermaid
flowchart TB
    A[SWITCH_BYTE] --> B{pos < len?}
    B -->|Yes| C[byte = input#91;pos#93;]
    C --> D[ip = table#91;byte#93;]
    B -->|No| E[ip = default]
```

### 出力

#### EMIT (arg: token_id)

トークンを出力します。
`KEYWORD_LOOKUP` の結果が保留されていれば、引数の代わりにそのトークンIDを使います。

```
EMIT token_id
  if has_pending_token:
    token_id = pending_token_id
    has_pending_token = false
  emit(token_id, mark, pos - mark)
  mark = pos
  check_zero_progress()
  ip = ip + 1
```

`check_zero_progress()` は、トークンの終わりが前回と同じ位置なら数を数え、100回続くとエラーで停止します。

#### EMIT_ERROR (arg: token_id)

エラートークンを出力します。
VMでの動作は `EMIT` と同じです。
コンパイラは `INVALID`（1）を引数にします。

#### EMIT_AND_JUMP (arg: packed)

`EMIT` の後に `JUMP` します。
引数は `(token_id << 14) | jump_target` です。

#### EMIT_SKIP

トークンを出力せずにスキップします（空白など）。

```
EMIT_SKIP
  mark = pos
  has_pending_token = false
  check_zero_progress()
  ip = ip + 1
```

#### EMIT_SKIP_AND_JUMP (arg: target)

`EMIT_SKIP` の後に `target` へジャンプします。

### モード

#### PUSH_MODE (arg: mode_id)

モードスタックにプッシュし、新しいモードに遷移します。

```
PUSH_MODE mode_id
  if mode_sp >= 64:
    エラーで停止
  mode_stack.push(mode)
  mode = mode_id
  ip = modes[mode_id].start_offset
```

#### POP_MODE

モードスタックからポップし、前のモードに戻ります。

```
POP_MODE
  if mode_sp > 0:
    mode = mode_stack.pop()
  # スタックが空なら現在のモードのまま
  ip = modes[mode].start_offset
```

### スキャン

#### SCAN_UNTIL (arg: const_id)

指定されたデリミタの直前までスキャンします。
見つからなければ入力の終端まで進みます。

```
SCAN_UNTIL const_id
  delimiter = constant_pool[const_id]
  pos = デリミタの開始位置（なければ len）
  failed = (デリミタが見つからなかった)
  ip = ip + 1
```

#### SCAN_UNTIL_ESCAPE (arg: config_id)

エスケープを飛ばしながらデリミタを探します。
定数プールの設定は `[u16 close_len][u16 escape_len][close][escape]`（ビッグエンディアン）です。

エスケープは次の2通りに扱います。

- エスケープがデリミタで始まる場合（例: デリミタ `{[`、エスケープ `{[{]}`）、デリミタの位置からエスケープが続けば、エスケープ全体を飛ばす
- エスケープがデリミタで終わる場合（例: デリミタ `"`、エスケープ `\"`）、デリミタの直前がエスケープの前半なら、そのデリミタを飛ばす

デリミタが見つかれば `pos` はその開始位置になり、見つからなければ入力の終端になります（`failed = true`）。

### キーワード

#### KEYWORD_LOOKUP (arg: table_id)

マッチしたテキストがキーワードかどうか確認し、次の `EMIT` で使うトークンIDを保留します。

```
KEYWORD_LOOKUP table_id
  table = keyword_tables[table_id]
  text = input[mark..pos]
  pending_token_id = table.keywords[text] || table.base_token_id
  has_pending_token = true
  ip = ip + 1
```

### 制御

#### HALT

実行を停止します。
エラーのない正常な終了です。

```
HALT
  return
```

## 4. DFA実行の詳細

### DfaTable::run

`crates/lexer_kit_core/src/dfa.rs` の `DfaTable::run` です（範囲検査の一部を省略）。

```rust
pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
    let mut state: u16 = 1; // 開始状態（0はdead state）
    let mut last_accept: Option<DfaMatch> = None;

    // 開始状態が受理なら長さ0のマッチ（"a*" など）
    if self.accept_tokens[state as usize] != DFA_NO_ACCEPT {
        last_accept = Some(DfaMatch { length: 0 });
    }

    for (i, &byte) in bytes.iter().enumerate() {
        let cls = self.byte_class[byte as usize];
        let idx = (state as usize) * (self.class_count as usize) + (cls as usize);
        if idx >= self.transitions.len() {
            break;
        }
        state = self.transitions[idx];
        if state == DFA_DEAD_STATE || state >= self.state_count {
            break;
        }
        if self.accept_tokens[state as usize] != DFA_NO_ACCEPT {
            last_accept = Some(DfaMatch { length: i + 1 });
        }
    }

    last_accept
}
```

### 時間計算量

DFA実行は入力長に対して線形時間 O(n) です。

- 各バイトに対して:
  - バイトクラス参照: O(1)
  - 遷移テーブル参照: O(1)
  - 受理状態チェック: O(1)

これにより、正規表現のバックトラッキングによる指数時間（ReDoS）を回避しています。

## 5. モードスタック

### 深さ制限

```rust
pub const MAX_MODE_STACK: usize = 64;
```

深さが制限を超えると実行時エラー（`LexerKit::VMError`）になります。

### モードID

モードIDは定義順に割り当てられ、モード0は常に `default` です。
`PUSH_MODE` の引数はモードIDで、VMはプログラムのモード一覧の位置でモードの開始オフセットを引きます。
プログラムバイナリの復号時（`crates/lexer_kit_core/src/format.rs`）に、モード一覧がモードIDの順に並んでいなければ読み込みエラーになります。

### 使用例: 文字列リテラル内の補間

```mermaid
stateDiagram-v2
    [*] --> default_
    default_ --> string: '"'
    string --> interpolation: '#{'
    interpolation --> string: '}'
    string --> default_: '"'

    note right of interpolation
        モードスタック:
        [default_, string]
    end note
```

## 6. エラー処理

### 不正なバイト

`SWITCH_BYTE` のデフォルト分岐でエラー処理を行います。
コンパイラは、任意の1バイトを消費して `INVALID` トークンを出力するコードを生成します。

```ruby
# lib/lexer_kit/builder/compiler.rb（compile_token_dispatch）
mark_label(default_label)
emit(IR::Opcode::MATCH_RANGE, (0 << 8) | 255) # 任意の1バイト
emit(IR::Opcode::EMIT_ERROR, LexerKit::INVALID_TOKEN_ID)
emit(IR::Opcode::JUMP, loop_start)
```

### マッチ失敗

`COMMIT_BEST` の `default_ip`、および `DFA_RUN_IF_MATCH`、`MATCH_LITERAL_OR_JUMP`、`LITERAL_TRIE_COMMIT` の `fail_target` が、このデフォルト分岐を指します。

### 実行時エラー

停止条件のうちエラーになるもの（2章）は、トークンを返さずに `LexerKit::VMError` になります。

## 7. パフォーマンス特性

### 計算量

| 操作 | 計算量 |
|------|--------|
| DFA実行 | O(n) |
| Trie参照 | O(m) （m = パターン長）|
| SWITCH_BYTE | O(1) |
| バイトクラス参照 | O(1) |

### メモリ使用量

| 構造 | サイズ |
|------|--------|
| モードスタック | 128バイト（64 × 2バイト）|
| プログラム（DFAテーブルなど） | `VmState` は参照のみを持つ |

### キャッシュ効率

- バイトクラステーブル: 256バイト（L1キャッシュに収まる）
- 遷移テーブル: 状態数 × クラス数 × 2バイト
- 連続メモリアクセスによるプリフェッチ効果
