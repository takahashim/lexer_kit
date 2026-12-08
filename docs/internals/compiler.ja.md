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
- `lib/lexer_kit/builder/validator.rb` - Validator（定義の検査）
- `lib/lexer_kit/builder/compiler.rb` - Compiler
- `lib/lexer_kit/ir/serializer.rb` - プログラムバイナリへのシリアライズ

## 1. コンパイルパイプライン

### 入力: Builder

```ruby
LexerKit.build do
  token :NUMBER, /[0-9]+/
  token :PLUS,   "+"
  token :MINUS,  "-"
  token :IDENT,  /[a-z]+/

  define_keywords :if, :else, :while

end
```

### 処理フロー

```mermaid
sequenceDiagram
    participant B as Builder
    participant V as Validator
    participant C as Compiler
    participant IR as CompiledProgram

    B->>V: validate!
    B->>C: compile()
    C->>C: assign_token_ids()
    C->>C: ensure_mode_id()（定義順）
    loop 各モード
        C->>C: compile_mode(mode_def)
        C->>C: compile_token_dispatch()
    end
    C->>C: check_modes_defined!
    C->>C: emit(HALT)
    C->>C: resolve_jumps()
    C->>C: finalize_literal_tries()
    C->>IR: new CompiledProgram
    B->>IR: to_binary（プログラムバイナリ）
    B->>IR: load_rust_native（拡張があれば）
```

`Builder#compile` は、まず `Validator` で定義を検査します。
検査で見つかる誤りは `LexerKit::BuildError` になります。

- 空文字列のパターン
- StringでもRegexpでもないパターン
- トークンを1つも定義していないモード
- delimitedトークンと同じモードにある、ほかのトークン
- `:INVALID` という名前のトークン（`keyword` で定義した場合も、定義時に誤りになる）
- 0から2^32 - 1の整数でない `version`
- 定義されていないモードへの `push:`

命令の引数がフィールドに収まらない場合（パック引数の上位10ビットに入らないトークンIDなど）、コンパイラは `LexerKit::CompileError` を出します。
シリアライズ時の上限超過（`ArgumentError`）も、`Builder#compile` が `LexerKit::CompileError` に変えます。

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
  token_meta: {...},        # トークンID→メタデータ
  version: @builder.version # ユーザーが指定するバージョン（既定値1）
)
```

`IR::Serializer` は、これをプログラムバイナリ（フォーマットバージョン4）にします。

## 2. トークンID割り当て

トークンID 0〜7は予約済みです。

| ID | 用途 |
|----|------|
| 0 | 内部の番兵（出力しない） |
| 1 | `:INVALID`（エラートークン） |
| 2〜7 | 将来のための予約 |

ユーザー定義のトークンには、定義順に8（`LexerKit::FIRST_USER_TOKEN_ID`）から割り当てます。
キーワードのトークンは、その後に続きます。

```ruby
def assign_token_ids
  @token_names = [:__RESERVED_0__, :INVALID, :__RESERVED_2__, ..., :__RESERVED_7__]
  @token_ids = { INVALID: LexerKit::INVALID_TOKEN_ID }

  # User-defined tokens start from FIRST_USER_TOKEN_ID (8)
  @builder.token_defs.each do |token_def|
    next if @token_ids.key?(token_def.name)

    id = @token_names.size
    @token_names << token_def.name
    @token_ids[token_def.name] = id
    token_def.token_id = id
  end

  # キーワード（各モードの keyword）
  @builder.mode_defs.each_value.flat_map(&:keywords).each do |keyword|
    # ...
  end
end
```

### モードID割り当て

モードIDは定義順に割り当てます。
モード0は常に `:default` です（`Builder` は最初に `:default` モードを作ります）。
コンパイラは、どの `PUSH_MODE` よりも先に、すべてのモードにIDを割り当てます。

プログラムはモードの開始オフセットをコンパイル順（定義順）に並べ、VMはその並びの位置でモードを引きます。
そのため、モードIDとモード一覧の順序は一致していなければなりません。
プログラムバイナリの復号時に、モード一覧がモードIDの順に並んでいないものは読み込みエラー（`LexerKit::InvalidBinaryError`）になります。
IDを割り当てたのにコンパイルされないモードが残った場合は、`check_modes_defined!` が `LexerKit::CompileError` を出します。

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
  # 1. 候補をfirst byteでグループ化（定義順を保つ）
  mode_def.tokens.each_with_index do |token_def, idx|
    order_map[token_def] = idx
    if token_def.literal?
      byte = token_def.pattern.getbyte(0)
      (candidates_by_byte[byte] ||= []) << token_def
    else
      regex = DFA::RegexAST::Regex.parse(token_def.pattern)
      DFA.first_byte_set(regex).each do |byte|
        (candidates_by_byte[byte] ||= []) << token_def
      end
    end
  end

  # 2. 同じ候補集合を持つバイトをまとめ、1つのラベルを共有する
  groups = group_bytes_by_candidates(candidates_by_byte)

  # 3. SWITCH_BYTE命令を出力
  emit(IR::Opcode::SWITCH_BYTE, jump_table_id)

  # 4. 各グループの処理を出力
  groups.each do |candidates, bytes|
    # ...
  end

  # 5. デフォルト分岐（1バイト消費してINVALIDを出力）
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

あるバイトで始まる候補の組み合わせによって、生成する命令が変わります。

| 候補 | 生成する命令 |
|------|-------------|
| リテラル1つ | `MATCH_LITERAL_OR_JUMP` |
| 正規表現1つ | `DFA_RUN_IF_MATCH` |
| リテラルのみ複数 | `LITERAL_TRIE_COMMIT` |
| 正規表現を含む複数 | `CLEAR_BEST`、`LITERAL_TRIE_RUN`、`DFA_RUN` + `SET_MATCH`、`COMMIT_BEST` |

失敗時のジャンプ先は、どれもデフォルト分岐（エラー処理）です。

### パック引数

`DFA_RUN_IF_MATCH`、`MATCH_LITERAL_OR_JUMP`、`EMIT_AND_JUMP`、`SET_MATCH`、`LITERAL_TRIE_COMMIT` は、24ビットの引数に2つの値を詰めます。

```
引数エンコーディング: (upper << 14) | lower
- upper (10bit): DFAテーブルID、定数ID、トークンID、定義順序のいずれか（最大1023）
- lower (14bit): ジャンプ先オフセット（最大16383）
```

値が収まらない場合、コンパイラは `LexerKit::CompileError` を出します（`packed_arg`）。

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

Trieのアクションはラベルで持ち、すべてのラベルが確定した後（`finalize_literal_tries`）でバイナリにします。

### 単一候補の場合

あるバイトで開始する候補が1つだけの場合、失敗時のジャンプ先を引数に埋め込んだ命令を使います。
別の分岐命令は必要ありません。

```ruby
if candidates.size == 1
  token_def = candidates.first
  if token_def.literal?
    const_id = @constant_pool.add(token_def.pattern)
    emit_match_literal_or_jump(const_id, default_label)
  elsif token_def.regex?
    dfa_id = compile_regex_to_dfa(token_def.pattern)
    emit_dfa_run_if_match(dfa_id, default_label)
  end
  compile_token_action(token_def, loop_start)
end
```

### 正規表現トークン → DFA

正規表現パターンはDFAにコンパイルされます。
同じパターン（sourceとoptionsが同じRegexp）のDFAは再利用します。

```ruby
def compile_regex_to_dfa(pattern)
  cache_key = pattern.is_a?(Regexp) ? [pattern.source, pattern.options] : pattern
  return @dfa_cache[cache_key] if @dfa_cache.key?(cache_key)

  dfa_id = @dfa_tables.size
  regex = DFA::RegexAST::Regex.parse(pattern)
  @dfa_tables << DFA.compile_regex(regex, 0)

  @dfa_cache[cache_key] = dfa_id
  dfa_id
end
```

### トークンのアクション

マッチ後のアクションは `compile_token_action` が生成します。

| トークン | 生成する命令 |
|----------|-------------|
| 通常 | `EMIT_AND_JUMP`（ループ先頭へ） |
| `skip: true` | `EMIT_SKIP_AND_JUMP`（ループ先頭へ） |
| `push:` あり | `EMIT`（または `EMIT_SKIP`）、`PUSH_MODE` |
| `pop: true` | `EMIT`（または `EMIT_SKIP`）、`POP_MODE` |

キーワードを持つトークンでは、この前に `KEYWORD_LOOKUP` を置きます（6章）。

## 5. Longest Match + 定義順序

LexerKitはFlexなどと同様の方式を採用しています。

1. Longest Match: 最も長くマッチするトークンを選択
2. 定義順序: 同じ長さの場合、先に定義されたトークンを優先

定義順序は、モード内でのトークンの位置です。

### 実装方式

```mermaid
sequenceDiagram
    participant VM
    participant Candidates

    VM->>VM: CLEAR_BEST (best_match_len = 0)
    VM->>Candidates: LITERAL_TRIE_RUN（リテラルをまとめて試行）
    Candidates-->>VM: マッチ長、定義順序（最良を更新し、位置を戻す）
    loop 各正規表現候補（定義順）
        VM->>Candidates: DFA_RUN
        Candidates-->>VM: マッチ長
        VM->>VM: SET_MATCH (定義順序とアクションを付け、最良を更新し、位置を戻す)
    end
    VM->>VM: COMMIT_BEST (最良マッチを採用)
```

### 生成されるバイトコード

正規表現を含む複数候補の場合です。

```ruby
emit(IR::Opcode::CLEAR_BEST)

# リテラルトークンをTrieでまとめて試行
if literal_tokens.any?
  trie_const_id = add_literal_trie(literal_tokens, order_map, action_label_map)
  emit(IR::Opcode::LITERAL_TRIE_RUN, trie_const_id)
end

# 正規表現トークンを定義順で試行
regex_tokens.each do |token_def|
  dfa_id = compile_regex_to_dfa(token_def.pattern)
  emit(IR::Opcode::DFA_RUN, dfa_id)
  emit_set_match(order_map[token_def], action_label_map[token_def])
end

emit_label_arg(IR::Opcode::COMMIT_BEST, default_label)
```

リテラルだけの場合は、これらを1命令にまとめた `LITERAL_TRIE_COMMIT` を使います。

### VMステート

最良マッチの追跡に使う `VmState`（`crates/lexer_kit_core/src/types.rs`）のフィールドです。

```rust
pub struct VmState<'a> {
    // ...
    pub last_match_len: usize,    // 直前のマッチ長（DFA_RUN等が設定）
    pub last_match_order: u16,    // 直前マッチの定義順序
    pub last_match_ip: u32,       // 直前マッチ時のジャンプ先
    pub best_match_len: usize,    // 最良マッチ長
    pub best_match_order: u16,    // 最良マッチの定義順序
    pub best_match_ip: u32,       // 最良マッチ時のジャンプ先
    // ...
}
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

同じモードのキーワードのうち、文字列全体に一致するものがある正規表現トークンに、`KEYWORD_LOOKUP` を付けます。
表には、そのトークンが文字列全体に一致するキーワードだけを入れます。

```ruby
keywords = keywords_of(token_def, mode_def)
emit(IR::Opcode::KEYWORD_LOOKUP, build_keyword_table(token_def, keywords)) if keywords.any?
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

通常モードは、`JUMP_IF_EOF`、`MARK`、First-byte dispatch のループになります。
EOFでは `HALT` します。

### delimited モード

特定のデリミタまでの内容を1つのトークンとして扱い、デリミタの後はブロックで定義した内側のモード（`名前_inner`）に入ります。
delimitedトークンを置いたモードには、ほかのトークンを置けません。

```ruby
delimited :TEXT, delimiter: "{{" do
  token :CLOSE, "}}", pop: true
end
```

生成されるバイトコード:
```
MARK
SCAN_UNTIL delimiter          # escape: があれば SCAN_UNTIL_ESCAPE config
EMIT token_id or EMIT_SKIP
JUMP_IF_EOF eof_label
MATCH_LITERAL delimiter
PUSH_MODE inner
JUMP start
eof_label:
HALT
```

## 8. ラベル解決

コンパイル時にはジャンプ先が未確定のため、ラベルを使用して後から解決します。

```ruby
def new_label
  label = :"label_#{@label_counter}"
  @label_counter += 1
  label
end

def mark_label(label)
  @labels[label] = current_offset
end

def emit_jump(opcode, label)
  @pending_jumps << [@instructions.size, label]
  emit(opcode, 0) # プレースホルダー
end

def resolve_jumps
  @pending_jumps.each do |instr_idx, label|
    offset = @labels[label]
    raise LexerKit::CompileError, "unresolved label #{label}" unless offset

    instr = @instructions[instr_idx]
    @instructions[instr_idx] = IR::Instruction.new(instr.opcode, offset)
  end
  # パック引数の命令も、ここで (upper << 14) | lower に詰める
end
```

## 9. 定数プール

リテラル文字列やTrieデータは定数プールに格納されます。

```ruby
class ConstantPool
  def add(value)
    value = value.b.freeze
    # 同じ値があれば再利用
    return @index[value] if @index.key?(value)

    id = @entries.size
    @entries << value
    @index[value] = id
    id
  end

  def add_uninterned(value)
    # 常に新しいエントリを追加（後から置換用）
    id = @entries.size
    @entries << value.b.freeze
    id
  end

  def replace(id, value)
    @entries[id] = value.b.freeze
    # ...
  end
end
```

## 10. 最適化

### DFAキャッシュ

同じパターンのDFAは再利用されます。

```ruby
@dfa_cache = {}  # [pattern.source, pattern.options] => dfa_id
```

### キーワードテーブルキャッシュ

同じトークン定義に対するキーワードテーブルは再利用されます。

```ruby
@keyword_cache = {}  # token_def => table_id
```

### first_byte_setによる候補削減

256バイトから実際に使用されるバイトのみに絞り込むことで、ジャンプテーブルのサイズと分岐数を削減します。

### 命令の融合

`EMIT` + `JUMP` は `EMIT_AND_JUMP` に、`EMIT_SKIP` + `JUMP` は `EMIT_SKIP_AND_JUMP` にまとめます。
リテラルだけの複数候補では、`CLEAR_BEST` + `LITERAL_TRIE_RUN` + `COMMIT_BEST` を `LITERAL_TRIE_COMMIT` にまとめます。
