# Opcode早見表

本ドキュメントはオペコード名、値、引数の一覧です。
詳細な挙動や実行モデルは `docs/ir-spec.ja.md` を参照してください。

## 区分

| 範囲 | 区分 |
|------|------|
| 0x01-0x0F | DFA |
| 0x10-0x1F | デリミタ/リテラル |
| 0x20-0x2F | 制御 |
| 0x30-0x3F | モード |
| 0x40-0x4F | トークン |
| 0xFF | 特殊 |

## オペコード一覧

| オペコード | 値 | 引数 | 概要 |
|-----------|-----|------|------|
| `DFA_RUN` | `0x01` | table_id | DFA実行 |
| `DFA_RUN_IF_MATCH` | `0x02` | (dfa_id << 14) \| fail_target | 失敗時ジャンプ埋め込みDFA |
| `SCAN_UNTIL` | `0x10` | const_id | デリミタまでスキャン |
| `SCAN_INDENTED_DELIM` | `0x11` | config_id | インデント付き終端デリミタ |
| `MATCH_LITERAL` | `0x12` | const_id | リテラルマッチ |
| `SCAN_UNTIL_ESCAPE` | `0x13` | config_id | エスケープ付きデリミタ |
| `MATCH_RANGE` | `0x14` | (lo << 8) \| hi | バイト範囲マッチ |
| `ADVANCE_MATCH` | `0x15` | - | last_match_len 分進める |
| `MATCH_LITERAL_OR_JUMP` | `0x16` | (const_id << 14) \| fail_target | リテラル＋失敗時ジャンプ |
| `SWITCH_BYTE` | `0x20` | table_id | バイト値で分岐 |
| `JUMP` | `0x21` | offset | 無条件ジャンプ |
| `JUMP_IF_FAIL` | `0x23` | offset | 失敗時ジャンプ |
| `JUMP_IF_EOF` | `0x24` | offset | EOF時ジャンプ |
| `PUSH_MODE` | `0x30` | mode_id | モードをプッシュ |
| `POP_MODE` | `0x31` | - | モードをポップ |
| `EMIT` | `0x40` | token_id | トークン発行 |
| `EMIT_SKIP` | `0x41` | - | スキップ |
| `EMIT_ERROR` | `0x42` | token_id | エラー発行 |
| `MARK` | `0x43` | - | 位置をマーク |
| `EMIT_AND_JUMP` | `0x44` | (token_id << 14) \| jump_target | 発行＋ジャンプ |
| `KEYWORD_LOOKUP` | `0x45` | table_id | キーワード検索 |
| `LITERAL_TRIE_RUN` | `0x46` | const_id | リテラルTrie実行 |
| <del>`SET_MATCH_ORDER`</del> | `0x47` | order | マッチ順序設定（旧互換） |
| <del>`SET_MATCH_IP`</del> | `0x48` | offset | マッチIP設定（旧互換） |
| `CLEAR_BEST` | `0x49` | - | 最良マッチクリア |
| <del>`UPDATE_BEST`</del> | `0x4A` | - | 最良マッチ更新（旧互換） |
| <del>`RESET_POS`</del> | `0x4B` | - | 位置リセット（旧互換） |
| `COMMIT_BEST` | `0x4C` | offset | 最良マッチ確定 |
| `SET_MATCH` | `0x4D` | (order << 14) \| action_ip | マッチ統合設定 |
| `LITERAL_TRIE_COMMIT` | `0x4E` | (const_id << 14) \| fail_target | リテラルTrie＋確定 |
| `EMIT_SKIP_AND_JUMP` | `0x4F` | jump_target | スキップ＋ジャンプ |
| `HALT` | `0xFF` | - | 実行停止 |

## 注意事項

- DFA系は開始状態が受理の場合、ゼロ長マッチを許可します。
- emit/skip系は連続ゼロ長操作が閾値を超えると停止します。
- 旧互換オペコードは `.lkt1` 互換のために残されています。

