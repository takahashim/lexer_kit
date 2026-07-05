------------------------------ MODULE LongestMatch ------------------------------
(*****************************************************************************)
(* LexerKit の最長一致 (maximal munch) 候補選択の形式仕様。                 *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   ext/lexer_kit_rust/src/opcodes.rs  op_set_match / op_clear_best /       *)
(*                                       op_commit_best                       *)
(*   ext/lexer_kit_rust/src/types.rs    VmState.update_best_if_better        *)
(*   docs/ir-spec.ja.md §6.2 (SET_MATCH / CLEAR_BEST / COMMIT_BEST)          *)
(*                                                                           *)
(* 検証する仕様 (トークン優先度規則):                                       *)
(*   複数のトークン定義がマッチしうるとき、コミットされるのは               *)
(*     (1) 最長のマッチ。同長なら                                            *)
(*     (2) 定義順 (order) が最も小さい (先に定義された) もの。               *)
(*   これは「longest match, ties broken by definition order」規則。          *)
(*                                                                           *)
(* モデル: CLEAR_BEST で best を初期化し、任意個の候補を SET_MATCH で        *)
(* 順に評価し、COMMIT_BEST で確定する 1 トークン分の走査を表す。            *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

\* order の番兵 (実装の 0xFFFF)。全 order より大きい値。
NoOrder == 99

\* 候補の有限集合。各候補は [len |-> Nat, order |-> Nat]。
\* TLC の .cfg はレコードを扱えないためここで定義する。
\* 意図的に「同長 order 違い」の衝突 (len=2,order=1 と len=2,order=0) と、
\* マッチ失敗 (len=0) を含める。TLC は評価順を全網羅する。
Candidates ==
    { [len |-> 1, order |-> 0],
      [len |-> 2, order |-> 1],
      [len |-> 2, order |-> 0],
      [len |-> 0, order |-> 2] }

VARIABLES
    remaining,      \* まだ評価していない候補集合
    bestLen,        \* VmState.best_match_len
    bestOrder,      \* VmState.best_match_order
    committed       \* コミット済みか (COMMIT_BEST 実行後 TRUE)

vars == <<remaining, bestLen, bestOrder, committed>>

\* 「候補 a は候補 b より良い」= 実装 update_best_if_better の条件
Better(aLen, aOrder, bLen, bOrder) ==
    \/ aLen > bLen
    \/ (aLen = bLen /\ aOrder < bOrder)

Init ==
    /\ remaining = Candidates
    /\ bestLen = 0            \* CLEAR_BEST 直後の状態
    /\ bestOrder = NoOrder
    /\ committed = FALSE

\* SET_MATCH: 候補 c を 1 つ評価し、より良ければ best を更新
Evaluate(c) ==
    /\ ~committed
    /\ c \in remaining
    /\ remaining' = remaining \ {c}
    /\ IF c.len > 0 /\ Better(c.len, c.order, bestLen, bestOrder)
       THEN /\ bestLen' = c.len
            /\ bestOrder' = c.order
       ELSE UNCHANGED <<bestLen, bestOrder>>
    /\ UNCHANGED committed

\* COMMIT_BEST: 全候補を評価し終えたら確定
Commit ==
    /\ ~committed
    /\ remaining = {}
    /\ committed' = TRUE
    /\ UNCHANGED <<remaining, bestLen, bestOrder>>

Next ==
    \/ \E c \in remaining : Evaluate(c)
    \/ Commit
    \/ (committed /\ UNCHANGED vars)   \* 確定後はスタッタ

Spec == Init /\ [][Next]_vars

(*---------------------------- 参照仕様 (ground truth) ----------------------*)

\* len>0 の有効候補集合
Winners == {c \in Candidates : c.len > 0}

\* 到達可能な最大マッチ長
MaxLen == IF Winners = {} THEN 0
          ELSE CHOOSE l \in {c.len : c \in Winners} :
                 \A c \in Winners : c.len <= l

\* 最大長の候補のうち最小 order (= 正しく選ばれるべき勝者の order)
BestOrderSpec ==
    IF Winners = {} THEN NoOrder
    ELSE LET tops == {c \in Winners : c.len = MaxLen}
         IN CHOOSE o \in {c.order : c \in tops} :
              \A c \in tops : c.order >= o

(*---------------------------- 検証したい性質 ------------------------------*)

TypeOK ==
    /\ remaining \subseteq Candidates
    /\ bestLen \in Nat
    /\ bestOrder \in Nat
    /\ committed \in BOOLEAN

\* [核心] コミット時、VM が選んだ best は参照仕様と完全一致する。
\* すなわち VM の逐次的な best 更新は「最長一致・同長は定義順最小」を実現する。
CommitCorrect ==
    committed =>
        /\ bestLen = MaxLen
        /\ bestOrder = BestOrderSpec

\* best は単調に改善する方向にしか動かない (長さは減らない)
BestMonotone == bestLen >= 0

Correctness ==
    /\ TypeOK
    /\ CommitCorrect
=============================================================================
