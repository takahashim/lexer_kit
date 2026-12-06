------------------------------- MODULE CommitBest -------------------------------
(*****************************************************************************)
(* CLEAR_BEST → SET_MATCH* → COMMIT_BEST の命令列実行の正しさの形式仕様。   *)
(*                                                                           *)
(* LongestMatch.tla は候補選択を抽象化して評価順非依存を検査した。本仕様は   *)
(* その一段実装寄りとして、コンパイラが並べる「命令列」を                    *)
(*   CLEAR_BEST; (DFA_RUN + SET_MATCH)*; COMMIT_BEST                          *)
(* の逐次実行としてモデル化し、以下を検査する:                              *)
(*   - best 追跡がプログラム順の逐次 SET_MATCH で正しく行われる (最長・       *)
(*     同長なら order 最小)                                                  *)
(*   - COMMIT_BEST が pos を mark+best_len に確定し best_ip へジャンプする     *)
(*   - ジャンプ先が validate_jump で検査され、有効か HALT のいずれか          *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_clear_best / op_set_match /    *)
(*       op_commit_best, VmState::update_best_if_better                      *)
(*   docs/ir-spec.ja.md §6.2 (CLEAR_BEST / SET_MATCH / COMMIT_BEST)          *)
(*                                                                           *)
(* 候補の長さは入力内に収まるものとする。mark+best_len が入力を超える       *)
(* 不正なプログラムでは commit_fits がエラー停止させる。その検査は Kani の   *)
(* commit_best_correct が受け持つ。                                          *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

NoOrder    == 999
InstrCount == 30     \* 有効な ip は 0..InstrCount-1
Mark       == 0      \* mark 位置 (固定)
DefaultIp  == 29     \* COMMIT_BEST の既定ジャンプ先 (best 無し時)

\* 候補列 (プログラム順)。各候補は DFA_RUN が定めた last_match_len と
\* SET_MATCH が定めた (order, action_ip)。意図的に:
\*   - 同長 len=2 の衝突 (order 1 と 2) → order 1 が勝つ                      *)
\*   - len=0 の候補 (マッチ失敗) → best を更新しない                         *)
Cands == << [len |-> 1, order |-> 3, ip |-> 21],
            [len |-> 2, order |-> 1, ip |-> 22],
            [len |-> 2, order |-> 2, ip |-> 23],
            [len |-> 0, order |-> 5, ip |-> 24] >>

VARIABLES idx, bestLen, bestOrder, bestIp, pos, ip, phase
vars == << idx, bestLen, bestOrder, bestIp, pos, ip, phase >>

\* CLEAR_BEST は Init に畳み込む (best を初期化した状態から開始)。
Init ==
    /\ idx = 1
    /\ bestLen = 0
    /\ bestOrder = NoOrder
    /\ bestIp = 0
    /\ pos = Mark
    /\ ip = 0
    /\ phase = "scan"

\* SET_MATCH: 候補 Cands[idx] を評価し、より良ければ best を更新。
\* (update_best_if_better: len>0 かつ (len>bestLen または 同長で order<bestOrder))
SetMatch ==
    /\ phase = "scan" /\ idx <= Len(Cands)
    /\ LET c == Cands[idx]
           better == c.len > 0 /\ (c.len > bestLen \/ (c.len = bestLen /\ c.order < bestOrder))
       IN /\ bestLen'   = IF better THEN c.len   ELSE bestLen
          /\ bestOrder' = IF better THEN c.order ELSE bestOrder
          /\ bestIp'    = IF better THEN c.ip    ELSE bestIp
    /\ idx' = idx + 1
    /\ UNCHANGED <<pos, ip, phase>>

\* COMMIT_BEST: 全候補処理後、best があれば pos=mark+best_len で best_ip へ、
\* 無ければ default_ip へ。ジャンプ先は validate_jump で検査。
Commit ==
    /\ phase = "scan" /\ idx > Len(Cands)
    /\ IF bestLen > 0
       THEN IF bestIp < InstrCount
            THEN /\ pos' = Mark + bestLen
                 /\ ip' = bestIp
                 /\ phase' = "done"
            ELSE /\ phase' = "halt"
                 /\ UNCHANGED <<pos, ip>>
       ELSE IF DefaultIp < InstrCount
            THEN /\ ip' = DefaultIp
                 /\ phase' = "done"
                 /\ UNCHANGED pos
            ELSE /\ phase' = "halt"
                 /\ UNCHANGED <<pos, ip>>
    /\ UNCHANGED <<idx, bestLen, bestOrder, bestIp>>

Next ==
    \/ SetMatch
    \/ Commit
    \/ (phase \in {"done", "halt"} /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

(*---------------------------- 宣言的な参照仕様 ----------------------------*)

MaxOf(S) == CHOOSE x \in S : \A y \in S : y <= x
MinOf(S) == CHOOSE x \in S : \A y \in S : x <= y

\* len>0 の候補のうち最長、同長なら order 最小 (= 勝つべき候補の添字)。無ければ 0。
RefWinnerIdx ==
    LET valid == { i \in DOMAIN Cands : Cands[i].len > 0 }
    IN IF valid = {} THEN 0
       ELSE LET maxL == MaxOf({ Cands[i].len : i \in valid })
                tops == { i \in valid : Cands[i].len = maxL }
                minO == MinOf({ Cands[i].order : i \in tops })
            IN CHOOSE i \in tops : Cands[i].order = minO

HasMatch == \E i \in DOMAIN Cands : Cands[i].len > 0

(*---------------------------- 検証したい不変条件 --------------------------*)

TypeOK ==
    /\ idx \in 1..(Len(Cands) + 1)
    /\ bestLen \in 0..10
    /\ bestOrder \in (0..10) \cup {NoOrder}
    /\ phase \in {"scan", "done", "halt"}

\* [核心1] 確定した best は、プログラム順逐次処理でも参照仕様 (最長・同長order最小)
\* と一致し、pos が mark+best_len に、ip が best_ip に確定する。
CommitCorrect ==
    (phase = "done" /\ HasMatch) =>
        LET w == RefWinnerIdx
        IN /\ bestLen = Cands[w].len
           /\ bestOrder = Cands[w].order
           /\ bestIp = Cands[w].ip
           /\ pos = Mark + Cands[w].len
           /\ ip = Cands[w].ip

\* [核心2] マッチ無しなら pos は不変で default_ip へジャンプ。
NoMatchCommit ==
    (phase = "done" /\ ~HasMatch) => (ip = DefaultIp /\ pos = Mark)

\* [核心3] done に至ったとき、ip は常に有効な命令位置 (境界外ジャンプしない)。
JumpValid ==
    (phase = "done") => ip \in 0..(InstrCount - 1)

Correctness ==
    /\ TypeOK
    /\ CommitCorrect
    /\ NoMatchCommit
    /\ JumpValid
=============================================================================
