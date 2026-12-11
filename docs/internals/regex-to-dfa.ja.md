# 正規表現→DFA変換仕様

このドキュメントでは、LexerKitが正規表現パターンをDFA（決定性有限オートマトン）に変換する過程を説明します。

## 概要

正規表現からDFAへの変換は、以下のパイプラインで行われます。

```mermaid
flowchart LR
    A[正規表現]
    B[AST]
    C[NFA]
    D[DFA]
    E[DFATable]

    subgraph RegexParser
        A --> B
    end

    subgraph "NFA.from_ast"
        B --> C
    end

    subgraph DFABuilder
        C --> D
    end

    subgraph "バイトクラス圧縮"
        D --> E
    end
```

#### 関連ファイル
- `lib/lexer_kit/dfa/regex_parser.rb` - RegexParser
- `lib/lexer_kit/dfa/nfa.rb` - NFA
- `lib/lexer_kit/dfa/dfa_builder.rb` - DFABuilder
- `lib/lexer_kit/ir/dfa_table.rb` - DFATable

## 1. RegexParser: 正規表現→AST

RegexParserは正規表現文字列を抽象構文木（AST）に変換します。

### ASTノードタイプ

| ノード | 構造 | 説明 |
|--------|------|------|
| `Literal` | `Struct.new(:byte, :meta)` | 単一バイト |
| `CharClass` | `Struct.new(:ranges, :negated, :meta)` | 文字クラス `[a-z]` |
| `Concat` | `Struct.new(:children, :meta)` | 連結 `abc` |
| `Alternation` | `Struct.new(:children, :meta)` | 選択 `a\|b` |
| `Quantifier` | `Struct.new(:child, :min, :max, :greedy, :meta)` | 量指定子 `*`, `+`, `?`, `{n,m}`（greedyは未使用） |
| `Group` | `Struct.new(:child, :meta)` | グループ `(...)` |
| `Any` | `Struct.new(:dummy, :meta)` | 任意文字 `.` |

### サポートする構文

```
基本:
  a        - リテラル文字
  .        - 任意の1文字（改行除く）
  [abc]    - 文字クラス
  [^abc]   - 否定文字クラス
  [a-z]    - 範囲指定

量指定子:
  *        - 0回以上
  +        - 1回以上
  ?        - 0回または1回
  {n}      - n回
  {n,}     - n回以上
  {n,m}    - n回以上m回以下

グループ:
  (...)    - キャプチャグループ（NFAでは非キャプチャと同等）
  (?:...)  - 非キャプチャグループ

選択:
  a|b      - aまたはb

エスケープシーケンス:
  \n \t \r \f \v \0      - 制御文字
  \b (文字クラス内のみ)  - バックスペース（クラス外は単語境界のため ParseError）
  \xHH                   - 16進数
  \uHHHH                 - Unicode
  \d \D \w \W \s \S      - 文字クラス省略形（文字クラス内では未対応）
  ^ $                    - アンカー（使用すると ParseError）
```

### UTF-8マルチバイト文字の扱い

UTF-8マルチバイト文字は、複数の`Literal`ノードを`Concat`で連結して表現します。

```ruby
# 例: "あ" (U+3042) → 0xE3 0x81 0x82
Concat.new([
  Literal.new(0xE3),
  Literal.new(0x81),
  Literal.new(0x82)
])
```

文字クラス内でもマルチバイト文字はコードポイント単位で扱われます。
`[あ-い]` のような範囲は `Utf8Range` でASTに展開されます。

#### 制限事項

- 否定文字クラスにマルチバイトを含めるとエラーになります。
- 範囲指定で片側だけがマルチバイトの場合はエラーになります。
- case_insensitive の対象はASCIIのみで、マルチバイトの大小文字変換は行いません。

### case_insensitive の処理

正規表現に`i`フラグがある場合、ASCII文字（A-Z, a-z）は両方の大文字小文字を含む`CharClass`に変換されます。

```ruby
# /a/i → [aA]
CharClass.new([[0x61, 0x61], [0x41, 0x41]], false)
```

## 2. NFA構築: Thompson構築法

Thompson構築法は、各ASTノードをNFAフラグメント（開始状態と受理状態のペア）に変換し、それらをε遷移で接続します。

### NFAの構造

```ruby
class NFA
  EPSILON = :epsilon  # ε遷移のマーカー

  attr_reader :start_state    # 開始状態（Integer）
  attr_reader :accept_state   # 受理状態（Integer）
  attr_reader :transitions    # Hash<state, Array<[input, target]>>
  attr_reader :token_id       # 受理時のトークンID
end
```

### 変換規則

#### Literal（単一バイト）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> start
    start --> accept: byte
    accept --> [*]
```

```ruby
start = new_state
accept = new_state
add_transition(start, accept, byte)
[start, accept]
```

#### Concat（連結）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> s1
    s1 --> a1: pattern1
    a1 --> s2: ε
    s2 --> a2: pattern2
    a2 --> [*]
```

各フラグメントの受理状態と次のフラグメントの開始状態をε遷移で接続します。

#### Alternation（選択）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> start
    start --> s1: ε
    start --> s2: ε
    s1 --> a1: pattern1
    s2 --> a2: pattern2
    a1 --> accept: ε
    a2 --> accept: ε
    accept --> [*]
```

新しい開始状態から各選択肢へε遷移で分岐し、各選択肢の受理状態から新しい受理状態へε遷移で合流します。

#### Quantifier: `*`（0回以上）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> start
    start --> child_start: ε
    start --> accept: ε
    child_start --> child_accept: pattern
    child_accept --> child_start: ε
    child_accept --> accept: ε
    accept --> [*]
```

- 開始状態から直接受理状態へ（0回マッチ）
- 子パターンの受理状態から子パターンの開始状態へ（繰り返し）

#### Quantifier: `+`（1回以上）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> start
    start --> child_start: ε
    child_start --> child_accept: pattern
    child_accept --> child_start: ε
    child_accept --> accept: ε
    accept --> [*]
```

`*`と異なり、開始状態から直接受理状態への遷移がありません（最低1回必要）。

#### Quantifier: `?`（0回または1回）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> start
    start --> child_start: ε
    start --> accept: ε
    child_start --> child_accept: pattern
    child_accept --> accept: ε
    accept --> [*]
```

繰り返しのε遷移がありません。

#### CharClass（文字クラス）

```mermaid
stateDiagram-v2
    direction LR
    [*] --> start
    start --> accept: byte1
    start --> accept: byte2
    start --> accept: ...
    accept --> [*]
```

範囲内の各バイトに対して遷移を追加します。否定文字クラスの場合は、範囲外の全バイト（0-255）に対して遷移を追加します。

## 3. DFA構築: Subset Construction

Subset Constructionは、NFAの状態集合をDFAの単一状態として扱うことで、非決定性を排除します。

### アルゴリズム

```
入力: NFA (開始状態 q₀, 受理状態集合 F, 遷移関数 δ)
出力: DFA

1. 初期状態 I₀ = ε-closure({q₀})
2. 未処理キュー W = [I₀]
3. 処理済み集合 D = {I₀}

4. while W が空でない:
     I = W.pop()
     for each byte in 0..255:
       J = ε-closure(move(I, byte))
       if J が空でない:
         if J ∉ D:
           D ← D ∪ {J}
           W ← W ∪ [J]
         δ_DFA(I, byte) = J

5. DFAの受理状態 = NFAの受理状態を含む状態集合
```

### ε-closure（ε閉包）

状態集合からε遷移のみで到達可能な全状態を計算します。

```ruby
def epsilon_closure(states)
  closure = Set.new(states)
  worklist = states.to_a

  while (state = worklist.pop)
    @transitions[state].each do |input, target|
      if input == EPSILON && !closure.include?(target)
        closure << target
        worklist << target
      end
    end
  end

  closure
end
```

### move関数

状態集合から特定のバイトで遷移可能な状態集合を計算します。

```ruby
def move(states, byte)
  result = Set.new
  states.each do |state|
    @transitions[state].each do |input, target|
      result << target if input == byte
    end
  end
  result
end
```

### 受理状態の判定

DFA状態（NFA状態の集合）がNFAの受理状態を含む場合、そのDFA状態は受理状態となります。

```ruby
if nfa_state_set.include?(@nfa.accept_state)
  @dfa_accept[state_id] = @nfa.token_id
end
```

## 4. バイトクラス圧縮

遷移テーブルのサイズを削減するため、同じ遷移パターンを持つバイトを「バイトクラス」としてグループ化します。

### 圧縮前後の比較

```
圧縮前: state_count × 256 エントリ
圧縮後: state_count × class_count エントリ

例: 20状態、32クラスの場合
    圧縮前: 20 × 256 = 5,120 エントリ
    圧縮後: 20 × 32  = 640 エントリ（87.5%削減）
```

### シグネチャ計算

各バイトの「シグネチャ」は、そのバイトで各DFA状態から遷移する先状態のリストです。

```ruby
def build_byte_classes
  signatures = {}
  (0..255).each do |byte|
    sig = @dfa_states.keys.map do |nfa_set|
      state = @dfa_states[nfa_set]
      @dfa_transitions[[state, byte]] || 0
    end
    signatures[byte] = sig
  end

  # 同じシグネチャを持つバイトを同じクラスに割り当て
  sig_to_class = {}
  class_count = 0
  byte_class = Array.new(256)

  (0..255).each do |byte|
    sig = signatures[byte]
    unless sig_to_class.key?(sig)
      sig_to_class[sig] = class_count
      class_count += 1
    end
    byte_class[byte] = sig_to_class[sig]
  end

  [byte_class, class_count]
end
```

## 5. DFATable: 最終出力

DFATableは、VM実行時に使用される最適化されたDFA表現です。

### 構造

```ruby
class DFATable
  attr_reader :byte_class      # Array<Integer> (256要素)
  attr_reader :class_count     # Integer
  attr_reader :transitions     # Array<Integer> (state_count × class_count)
  attr_reader :accept_tokens   # Array<Integer> (state_count要素、非受理は0xFFFF)
end
```

### 遷移の計算

```ruby
def transition(state, byte)
  cls = @byte_class[byte]                    # バイト → クラス変換 O(1)
  @transitions[state * @class_count + cls]   # 遷移テーブル参照 O(1)
end
```

### バイナリフォーマット

```
[Header (4 bytes)]
  state_count  (u16)
  class_count  (u16)

[Byte Class Table (256 bytes)]
  byte_class[0..255]  (u8 × 256)

[Transitions (state_count × class_count × 2 bytes)]
  transitions[state × class_count + class]  (u16 × ...)

[Accept States]
  count  (u16)
  (state, token_id) pairs  (u16, u16) × count
```

## 具体例: `/[a-z]+/` の変換

### Step 1: AST

```
Quantifier(min=1, max=∞, greedy=true)
└── CharClass(ranges=[[97, 122]], negated=false)
```

### Step 2: NFA

```mermaid
stateDiagram-v2
    direction LR
    [*] --> 0
    0 --> 1: ε
    1 --> 2: a-z
    2 --> 1: ε
    2 --> 3: ε
    3 --> [*]
```

- 状態0: 開始
- 状態1: CharClassの開始
- 状態2: CharClassの受理
- 状態3: 全体の受理

### Step 3: DFA

```mermaid
stateDiagram-v2
    direction LR
    [*] --> D0
    D0 --> D1: a-z
    D1 --> D1: a-z
    D1 --> [*]
```

- D0 = ε-closure({0}) = {0, 1}
- D1 = ε-closure(move({0,1}, 'a')) = {1, 2, 3} → 受理状態

### Step 4: バイトクラス圧縮

| バイト範囲 | クラス |
|------------|--------|
| 0x00-0x60 (NUL-`) | 0 (dead) |
| 0x61-0x7A (a-z) | 1 |
| 0x7B-0xFF ({-...) | 0 (dead) |

class_count = 2
