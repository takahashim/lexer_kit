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
- `ext/lexer_kit/lexer_kit_vm.c` - C実装

## 1. VMステート

### 構造

```c
typedef struct {
    // 位置情報
    const uint8_t *bytes;    // 入力バイト列
    size_t len;              // 入力長
    size_t pos;              // 現在位置
    size_t mark;             // マーク位置（トークン開始位置）

    // 実行制御
    uint32_t ip;             // 命令ポインタ

    // モードスタック
    uint16_t mode_stack[MAX_MODE_STACK];
    uint8_t mode_sp;
    uint16_t mode;

    // マッチング状態
    size_t last_match_len;   // 直前のマッチ長
    uint16_t last_match_order; // 直前マッチの定義順序
    uint32_t last_match_ip;  // 直前マッチ時のジャンプ先
    size_t best_match_len;   // 最良マッチ長
    uint32_t best_match_ip;  // 最良マッチ時のジャンプ先
    uint16_t best_match_order; // 最良マッチの定義順序

    int failed;              // 直前のマッチ結果
    uint16_t pending_token_id; // keyword lookupの結果
    int has_pending_token;   // pending_token_idの有効フラグ
} lkt_vm_t;
```

### 状態遷移図

```mermaid
stateDiagram-v2
    [*] --> Initialized: reset()
    Initialized --> Running: step()
    Running --> Running: step()
    Running --> Yielding: EMIT
    Yielding --> Running: 継続
    Running --> Halted: HALT/EOF
    Halted --> [*]
```

## 2. 実行モデル

### 命令フェッチ・デコード・実行サイクル

```mermaid
flowchart TB
    A[開始] --> B{EOF?}
    B -->|Yes| C[HALT]
    B -->|No| D[命令フェッチ]
    D --> E[デコード]
    E --> F[実行]
    F --> G{EMIT?}
    G -->|Yes| H[トークン出力]
    H --> I{継続?}
    I -->|Yes| B
    I -->|No| C
    G -->|No| J{HALT?}
    J -->|Yes| C
    J -->|No| B
    C --> K[終了]
```

### 停止条件

1. `HALT`命令の実行
2. 入力の終端（EOF）で`JUMP_IF_EOF`が成立
3. 不正な命令ポインタ

## 3. オペコードセマンティクス

### 位置制御

#### MARK

現在位置をマークとして記録します。トークンの開始位置になります。

```
MARK
  mark = pos
```

#### RESET_POS

位置をマークにリセットします。マッチ試行後の巻き戻しに使用します。

```
RESET_POS
  pos = mark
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
    ip = ip + 1
  else:
    # 失敗時の処理は呼び出し側に依存
```

#### MATCH_RANGE (arg: packed)

バイト範囲にマッチするか確認します。argは`(low << 8) | high`形式。

```
MATCH_RANGE packed
  low = (packed >> 8) & 0xFF
  high = packed & 0xFF
  if low <= input[pos] <= high:
    pos = pos + 1
    ip = ip + 1
  else:
    # 失敗
```

#### DFA_RUN (arg: dfa_id)

DFAを実行し、最長マッチを探します。

```
DFA_RUN dfa_id
  dfa = dfa_tables[dfa_id]
  match_len = run_dfa(dfa, input[pos..])
  last_match_len = match_len
  pos = pos + match_len
  ip = ip + 1
```

#### DFA_RUN_IF_MATCH (arg: packed)

単一候補の正規表現トークン用の最適化命令です。失敗時のジャンプ先が引数に埋め込まれているため、別途`JUMP_IF_FAIL`命令を必要としません。

引数エンコーディング: `(dfa_id << 16) | fail_target`
- dfa_id (8bit): DFAテーブルID
- fail_target (16bit): 失敗時のジャンプ先オフセット

```
DFA_RUN_IF_MATCH packed
  dfa_id = (packed >> 16) & 0xFF
  fail_target = packed & 0xFFFF
  dfa = dfa_tables[dfa_id]
  match_len = run_dfa(dfa, input[pos..])
  if match_len > 0:
    last_match_len = match_len
    pos = pos + match_len
    ip = ip + 1        # 次の命令へ
  else:
    last_match_len = 0
    ip = fail_target   # 失敗時は直接ジャンプ
```

```mermaid
flowchart TB
    A[開始] --> B[state = 1]
    B --> C{EOF?}
    C -->|Yes| H[終了]
    C -->|No| D[byte = input#91;pos#93;]
    D --> E[class = byte_class#91;byte#93;]
    E --> F[state = transitions#91;state × class_count + class#93;]
    F --> G{state == DEAD?}
    G -->|Yes| H
    G -->|No| I{accept_tokens#91;state#93; != NONE?}
    I -->|Yes| J[last_accept = state<br/>last_accept_pos = pos]
    I -->|No| K[pos++]
    J --> K
    K --> C
    H --> L[return last_accept_pos]
```

#### LITERAL_TRIE_RUN (arg: const_id)

Trieを実行し、最長マッチするリテラルを探します。

```
LITERAL_TRIE_RUN const_id
  trie = constant_pool[const_id]
  result = run_trie(trie, input[pos..])
  if result.matched:
    last_match_len = result.length
    last_match_ip = result.action_ip
    last_match_order = result.order
```

### 最良マッチ

#### CLEAR_BEST

最良マッチ状態をリセットします。

```
CLEAR_BEST
  best_match_len = 0
  best_match_ip = INVALID
  best_match_order = 0xFFFF
```

#### UPDATE_BEST

現在のマッチが最良より長ければ更新します。同じ長さの場合は定義順序で比較します。

```
UPDATE_BEST
  if last_match_len > best_match_len:
    best_match_len = last_match_len
    best_match_ip = last_match_ip
    best_match_order = last_match_order
  elif last_match_len == best_match_len && last_match_order < best_match_order:
    best_match_ip = last_match_ip
    best_match_order = last_match_order
```

#### SET_MATCH_ORDER (arg: order)

現在のマッチ候補の定義順序を設定します。

```
SET_MATCH_ORDER order
  current_order = order
```

#### SET_MATCH_IP (arg: ip)

現在のマッチ候補のアクションIPを設定します。

```
SET_MATCH_IP ip
  current_action_ip = ip
```

#### COMMIT_BEST (arg: default_ip)

最良マッチを確定し、対応するアクションにジャンプします。

```
COMMIT_BEST default_ip
  if best_match_len > 0:
    pos = mark + best_match_len
    ip = best_match_ip
  else:
    ip = default_ip  # デフォルト（エラー処理など）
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
    byte = input[pos]
    ip = table.lookup[byte]  # O(1)ルックアップ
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

```
EMIT token_id
  yield(token_id, mark, pos - mark)
  mark = pos
  ip = ip + 1
```

#### EMIT_SKIP

トークンを出力せずにスキップします（空白など）。

```
EMIT_SKIP
  # 何も出力しない
  mark = pos
  ip = ip + 1
```

#### EMIT_ERROR (arg: token_id)

エラートークンを出力します。

```
EMIT_ERROR token_id
  yield(token_id, mark, pos - mark)
  ip = ip + 1
```

### モード

#### PUSH_MODE (arg: mode_id)

モードスタックにプッシュし、新しいモードに遷移します。

```
PUSH_MODE mode_id
  mode_stack.push(current_mode)
  current_mode = mode_id
  ip = modes[mode_id]  # モードの開始オフセットへジャンプ
```

#### POP_MODE

モードスタックからポップし、前のモードに戻ります。

```
POP_MODE
  if mode_stack.empty:
    # エラーまたはデフォルトモード
  else:
    current_mode = mode_stack.pop()
    ip = modes[current_mode]
```

### スキャン

#### SCAN_UNTIL (arg: const_id)

指定されたデリミタまでスキャンします。

```
SCAN_UNTIL const_id
  delimiter = constant_pool[const_id]
  while pos < len:
    if input[pos..] starts with delimiter:
      break
    pos = pos + 1
  ip = ip + 1
```

#### SCAN_INDENTED_DELIM (arg: config_id)

インデントベースのデリミタ（text_block）をスキャンします。

```
SCAN_INDENTED_DELIM config_id
  config = parse_text_block_config(constant_pool[config_id])
  # インデントレベルを計算
  # デリミタまたはインデント条件を満たすまでスキャン
```

### キーワード

#### KEYWORD_LOOKUP (arg: table_id)

マッチしたテキストがキーワードかどうか確認し、トークンIDを置換します。

```
KEYWORD_LOOKUP table_id
  table = keyword_tables[table_id]
  text = input[mark..pos]
  if table.keywords.has_key?(text):
    pending_token_id = table.keywords[text]
  else:
    pending_token_id = table.base_token_id
```

### 制御

#### HALT

実行を停止します。

```
HALT
  return
```

#### NOP

何もしません。

```
NOP
  ip = ip + 1
```

## 4. DFA実行の詳細

### lkt_dfa_run

```c
static size_t lkt_dfa_run(
    lkt_dfa_table_t *dfa,
    const uint8_t *bytes,
    size_t len,
    size_t start_pos
) {
    uint16_t state = 1;  // 開始状態（0はdead state）
    uint16_t last_accept_token = DFA_NO_ACCEPT;
    size_t last_accept_pos = 0;

    for (size_t i = start_pos; i < len && state != DFA_DEAD_STATE; i++) {
        uint8_t byte = bytes[i];
        uint8_t cls = dfa->byte_class[byte];
        state = dfa->transitions[state * dfa->class_count + cls];

        uint16_t token = dfa->accept_tokens[state];
        if (token != DFA_NO_ACCEPT) {
            last_accept_token = token;
            last_accept_pos = i + 1;
        }
    }

    return last_accept_pos - start_pos;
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

```c
#define MAX_MODE_DEPTH 16
```

深さが制限を超えると実行時エラーになります。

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

`SWITCH_BYTE`のデフォルト分岐でエラー処理を行います。

```ruby
# コンパイラ生成コード
set_label(default_label)
if @builder.error_token
  error_id = @token_ids[@builder.error_token]
  emit(IR::Opcode::MATCH_RANGE, (0 << 8) | 255)  # 任意の1バイト
  emit(IR::Opcode::EMIT_ERROR, error_id)
else
  emit(IR::Opcode::MATCH_RANGE, (0 << 8) | 255)
  emit(IR::Opcode::EMIT_SKIP)
end
emit(IR::Opcode::JUMP, loop_start)
```

### マッチ失敗

`COMMIT_BEST`のdefault_ipでエラー処理にジャンプします。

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
| VMステート | ~100バイト |
| モードスタック | 32バイト（16 × 2バイト）|
| DFAテーブル（参照） | ポインタのみ |

### キャッシュ効率

- バイトクラステーブル: 256バイト（L1キャッシュに収まる）
- 遷移テーブル: 状態数 × クラス数 × 2バイト
- 連続メモリアクセスによるプリフェッチ効果

