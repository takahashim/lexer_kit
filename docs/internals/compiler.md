# コンパイラ仕様

このドキュメントでは、LexerKitのBuilderで定義されたトークンがどのようにIR（中間表現）に変換されるかを説明します。

## 概要

コンパイラは、DSLで定義されたトークン定義を実行可能なバイトコードに変換します。

```mermaid
flowchart TB
    subgraph Builder
        A[token定義] --> B[TokenDef]
        C[mode定義] --> D[ModeDef]
        E[keyword定義] --> F[KeywordTable]
    end

    subgraph Compiler
        B --> G[compile_mode]
        D --> G
        G --> H[compile_token_dispatch]
        H --> I[SWITCH_BYTE生成]
        H --> J[LITERAL_TRIE生成]
        H --> K[DFA_RUN生成]
    end

    subgraph Output
        I --> L[IR::CompiledProgram]
        J --> L
        K --> L
        F --> L
    end
```

#### 関連ファイル
- `lib/lexer_kit/builder.rb` - Builder DSL
- `lib/lexer_kit/builder/token_def.rb` - TokenDef
- `lib/lexer_kit/builder/mode_def.rb` - ModeDef
- `lib/lexer_kit/builder/compiler.rb` - Compiler

## 1. コンパイルパイプライン

### 入力: Builder

```ruby
LexerKit.build do
  token :NUMBER, /[0-9]+/
  token :PLUS,   "+"
  token :MINUS,  "-"
  token :IDENT,  /[a-z]+/

  define_keywords :if, :else, :while

  error :INVALID
end
```

### 処理フロー

```mermaid
sequenceDiagram
    participant B as Builder
    participant C as Compiler
    participant IR as CompiledProgram

    B->>C: compile()
    C->>C: assign_token_ids()
    loop 各モード
        C->>C: compile_mode(mode_def)
        C->>C: compile_token_dispatch()
    end
    C->>C: emit(HALT)
    C->>C: resolve_jumps()
    C->>C: finalize_literal_tries()
    C->>IR: new CompiledProgram
```

### 出力: IR::CompiledProgram

```ruby
IR::CompiledProgram.new(
  instructions: [...],      # 命令列
  dfa_tables: [...],        # DFAテーブル
  jump_tables: [...],       # ジャンプテーブル
  constant_pool: ...,       # 定数プール
  modes: {...},             # モード名→開始オフセット
  token_names: [...],       # トークン名リスト
  mode_names: [...],        # モード名リスト
  keyword_tables: [...],    # キーワードテーブル
  version: 1
)
```

## 2. トークンID割り当て

トークンIDは定義順に0から割り当てられます。

```ruby
def assign_token_ids
  @builder.token_defs.each do |token_def|
    unless @token_ids.key?(token_def.name)
      id = @token_names.size
      @token_names << token_def.name
      @token_ids[token_def.name] = id
      token_def.token_id = id
    end
  end

  # エラートークン
  if @builder.error_token
    # ...
  end

  # キーワード
  @builder.keywords.each_value do |name|
    # ...
  end
end
```

## 3. First-Byte Dispatch

最初のバイトで候補トークンを絞り込む最適化です。

### 仕組み

```mermaid
flowchart TB
    A[入力バイト] --> B{SWITCH_BYTE}
    B -->|'0'-'9'| C[NUMBER候補]
    B -->|'+'| D[PLUS候補]
    B -->|'-'| E[MINUS候補]
    B -->|'a'-'z'| F[IDENT候補]
    B -->|その他| G[デフォルト/エラー]
```

### 実装

```ruby
def compile_token_dispatch(mode_def, loop_start)
  # 1. 候補をfirst byteでグループ化
  candidates_by_byte = {}
  mode_def.tokens.each do |token_def|
    if token_def.literal?
      byte = token_def.pattern.getbyte(0)
      (candidates_by_byte[byte] ||= []) << token_def
    else
      first_bytes = DFA.first_byte_set(token_def.pattern)
      first_bytes.each do |byte|
        (candidates_by_byte[byte] ||= []) << token_def
      end
    end
  end

  # 2. ジャンプテーブル作成
  jump_table_entries = {}
  candidates_by_byte.keys.each do |byte|
    jump_table_entries[byte] = new_label
  end

  # 3. SWITCH_BYTE命令を出力
  emit(IR::Opcode::SWITCH_BYTE, jump_table_id)

  # 4. 各バイトの処理を出力
  candidates_by_byte.each do |byte, candidates|
    # ...
  end
end
```

### first_byte_set の計算

正規表現パターンの最初にマッチ可能なバイト集合を計算します。

```ruby
# DFA.first_byte_set の動作
# /[a-z]+/ → {0x61..0x7A}  (a-z)
# /[0-9]*[a-z]/ → {0x30..0x39, 0x61..0x7A}  (0-9, a-z)
```

## 4. マッチング戦略

### リテラルトークン → LITERAL_TRIE

同じfirst byteを持つ複数のリテラルトークンは、Trie（プレフィックス木）にまとめられます。

```mermaid
flowchart TB
    subgraph Trie["LITERAL_TRIE"]
        R[root] -->|'='| E1["="]
        E1 -->|'='| E2["=="]
        E2 -->|'='| E3["==="]
        R -->|'!'| N1["!"]
        N1 -->|'='| N2["!="]
    end
```

#### バイナリフォーマット
```
[Header]
  node_count  (u32, big-endian)
  edge_count  (u32, big-endian)

[Nodes] × node_count
  edge_start  (u32)  - edges配列内の開始位置
  edge_count  (u16)  - このノードからの辺の数
  order       (u16)  - 定義順序（受理時）、0xFFFF=非受理
  action_ip   (u32)  - ジャンプ先アドレス、0xFFFFFFFF=非受理

[Edges] × edge_count
  byte        (u8)   - 遷移バイト
  child_idx   (u32)  - 子ノードインデックス
```

### 正規表現トークン → DFA_RUN / DFA_RUN_IF_MATCH

正規表現パターンはDFAにコンパイルされ、状況に応じて異なる命令で実行されます。

#### 単一候補の場合: DFA_RUN_IF_MATCH

あるバイトで開始する候補が1つの正規表現のみの場合、`DFA_RUN_IF_MATCH`命令を使用します。この命令は失敗時のジャンプ先を引数に埋め込むことで、別途`JUMP_IF_FAIL`命令を必要としません。

```
引数エンコーディング: (dfa_id << 16) | fail_target
- dfa_id (8bit): DFAテーブルID（最大256）
- fail_target (16bit): 失敗時のジャンプ先（最大65536）
```

```ruby
# 単一候補の場合
if candidates.size == 1 && token_def.regex?
  dfa_id = compile_regex_to_dfa(token_def.pattern)
  emit_dfa_run_if_match(dfa_id, default_label)  # JUMP_IF_FAIL不要
  compile_token_action(token_def, loop_start)
end
```

#### 複数候補の場合: DFA_RUN

複数のトークンが同じバイトで開始する場合、`DFA_RUN`命令を使用し、最良マッチ追跡を行います。

```ruby
def compile_regex_to_dfa(pattern)
  cache_key = pattern.is_a?(Regexp) ? pattern.source : pattern
  return @dfa_cache[cache_key] if @dfa_cache.key?(cache_key)

  dfa_id = @dfa_tables.size
  dfa_table = DFA.compile_regex(pattern, 0)
  @dfa_tables << dfa_table

  @dfa_cache[cache_key] = dfa_id
  dfa_id
end
```

## 5. Longest Match + 定義順序

LexerKitはFlexなどと同様の方式を採用しています：

1. Longest Match: 最も長くマッチするトークンを選択
2. 定義順序: 同じ長さの場合、先に定義されたトークンを優先

### 実装方式

```mermaid
sequenceDiagram
    participant VM
    participant Candidates

    VM->>VM: CLEAR_BEST (best_match_len = 0)
    loop 各候補（定義順）
        VM->>Candidates: マッチ試行
        Candidates-->>VM: マッチ長
        VM->>VM: UPDATE_BEST (長ければ更新)
        VM->>VM: RESET_POS (位置リセット)
    end
    VM->>VM: COMMIT_BEST (最良マッチを採用)
```

### 生成されるバイトコード

```ruby
emit(IR::Opcode::CLEAR_BEST)

# リテラルトークンをTrieでまとめて試行
emit(IR::Opcode::LITERAL_TRIE_RUN, trie_const_id)
emit(IR::Opcode::UPDATE_BEST)
emit(IR::Opcode::RESET_POS)

# 正規表現トークンを定義順で試行
candidates.each do |token_def|
  next unless token_def.regex?

  dfa_id = compile_regex_to_dfa(token_def.pattern)
  emit(IR::Opcode::DFA_RUN, dfa_id)
  emit(IR::Opcode::SET_MATCH_ORDER, order_map[token_def])
  emit_label_arg(IR::Opcode::SET_MATCH_IP, action_label_map[token_def])
  emit(IR::Opcode::UPDATE_BEST)
  emit(IR::Opcode::RESET_POS)
end

emit_label_arg(IR::Opcode::COMMIT_BEST, default_label)
```

### VMステート

```c
typedef struct {
    // ...
    size_t last_match_len;   // 直前のマッチ長（DFA_RUN等が設定）
    uint16_t last_match_order; // 直前マッチの定義順序
    uint32_t last_match_ip;  // 直前マッチ時のジャンプ先
    size_t best_match_len;   // 最良マッチ長
    uint16_t best_match_order; // 最良マッチの定義順序
    uint32_t best_match_ip;  // 最良マッチ時のジャンプ先
} lkt_vm_t;
```

### 優先順位の例

```ruby
token :IF,    "if"      # order=0
token :IDENT, /[a-z]+/  # order=1
```

入力 `"if"`:
- `"if"` (リテラル): 長さ2, order=0
- `"if"` (正規表現): 長さ2, order=1
- → 同じ長さなのでorder=0の`:IF`を選択

入力 `"ifx"`:
- `"if"` (リテラル): 長さ2, order=0
- `"ifx"` (正規表現): 長さ3, order=1
- → 長さ3が最長なので`:IDENT`を選択

## 6. キーワード処理

キーワードは識別子トークンにマッチした後、キーワードテーブルで置換されます。

### 定義

```ruby
define_keywords :if, :else, :while
```

### 生成されるバイトコード

```ruby
if should_attach_keywords?(token_def)
  table_id = build_keyword_table(token_def)
  emit(IR::Opcode::KEYWORD_LOOKUP, table_id)
end
```

### KeywordTableの構造

```ruby
IR::KeywordTable.new(
  base_token_id: @token_ids[:IDENT],
  keywords: {
    "if"    => @token_ids[:IF],
    "else"  => @token_ids[:ELSE],
    "while" => @token_ids[:WHILE]
  }
)
```

## 7. モード処理

モードは状態遷移による字句解析の分離を実現します。

### 通常モード

```mermaid
stateDiagram-v2
    [*] --> default_
    default_ --> string: '"'
    string --> default_: '"'
    default_ --> comment: '/*'
    comment --> default_: '*/'
```

### delimited モード

特定のデリミタで囲まれた内容を1つのトークンとして扱います。

```ruby
mode :string, delimited: { name: :STRING, delimiter: '"', pop: true }
```

生成されるバイトコード:
```
MARK
SCAN_UNTIL delimiter
EMIT or EMIT_SKIP
JUMP_IF_EOF eof_label
MATCH_LITERAL delimiter
POP_MODE
```

### text_block モード

インデントベースのデリミタ（HEREDOCなど）を処理します。

```ruby
mode :heredoc, delimited: {
  name: :HEREDOC_CONTENT,
  delimiter: "END",
  text_block: { open_len: 3, indent: :same_or_less }
}
```

## 8. ラベル解決

コンパイル時にはジャンプ先が未確定のため、ラベルを使用して後から解決します。

```ruby
def new_label
  label = @label_counter
  @label_counter += 1
  label
end

def set_label(label)
  @labels[label] = current_offset
end

def emit_jump(opcode, label)
  @pending_jumps << [@instructions.size, label]
  emit(opcode, 0)  # プレースホルダー
end

def resolve_jumps
  @pending_jumps.each do |instr_idx, label|
    offset = @labels[label]
    raise "unresolved label #{label}" unless offset

    instr = @instructions[instr_idx]
    @instructions[instr_idx] = IR::Instruction.new(instr.opcode, offset)
  end
end
```

## 9. 定数プール

リテラル文字列やTrieデータは定数プールに格納されます。

```ruby
class ConstantPool
  def add(value)
    # 同じ値があれば再利用
    return @index[value] if @index.key?(value)

    id = @constants.size
    @constants << value
    @index[value] = id
    id
  end

  def add_uninterned(value)
    # 常に新しいエントリを追加（後から置換用）
    id = @constants.size
    @constants << value
    id
  end

  def replace(id, value)
    @constants[id] = value
  end
end
```

## 10. 最適化

### DFAキャッシュ

同じパターンのDFAは再利用されます。

```ruby
@dfa_cache = {}  # pattern.source => dfa_id
```

### キーワードテーブルキャッシュ

同じトークン定義に対するキーワードテーブルは再利用されます。

```ruby
@keyword_cache = {}  # token_def => table_id
```

### first_byte_setによる候補削減

256バイトから実際に使用されるバイトのみに絞り込むことで、ジャンプテーブルのサイズと分岐数を削減します。
