-------------------------------- MODULE Progress --------------------------------
(*****************************************************************************)
(* LexerKit の停止性 (termination) の形式仕様。                             *)
(*                                                                           *)
(* lexer は「マッチ → EMIT」を繰り返すが、0 バイトしか進まないトークン       *)
(* (例: 空マッチのループ) が無限に発行される危険がある。実装はこれを         *)
(* ゼロ進捗検出で防ぎ、必ず停止することを保証する。本仕様はその停止性を      *)
(* 時相性質 <>halted (いつか必ず halt する) として検査する。               *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  check_zero_progress:              *)
(*       pos == last_emit_pos なら zero_progress_count++、                   *)
(*       MAX_ZERO_PROGRESS_TOKENS 到達で停止し、VMError を報告する。         *)
(*       前進すればカウンタ reset。本仕様は正常停止とエラー停止を区別せず、 *)
(*       どちらも halted として扱う。                                        *)
(*   crates/lexer_kit_core/src/types.rs  MAX_ZERO_PROGRESS_TOKENS = 100      *)
(*   docs/ir-spec.ja.md §6.2 (ゼロ進捗検出)                                  *)
(*                                                                           *)
(* 加えて EOF (pos = InputLen) 到達時の HALT もモデル化する。               *)
(*****************************************************************************)
EXTENDS Naturals

CONSTANTS
    InputLen,   \* 入力バイト長
    MaxZero     \* MAX_ZERO_PROGRESS_TOKENS。実装は 100。検査では小さい値で十分

ASSUME InputLen \in Nat
ASSUME MaxZero \in Nat /\ MaxZero > 0

VARIABLES
    pos,          \* EMIT 時点の位置 (VmState.pos)。emit をまたいで単調非減少
    lastEmitPos,  \* VmState.last_emit_pos
    zpc,          \* VmState.zero_progress_count
    halted        \* HALT に達したか

vars == <<pos, lastEmitPos, zpc, halted>>

Init ==
    /\ pos = 0
    /\ lastEmitPos = 0
    /\ zpc = 0
    /\ halted = FALSE

\* 1 トークン分の EMIT。マッチで pos を pos..InputLen に定め、check_zero_progress。
Emit ==
    /\ ~halted
    /\ \E newpos \in pos..InputLen :
         /\ pos' = newpos
         /\ IF newpos = lastEmitPos
            THEN \* ゼロ進捗: カウンタを進め、上限で HALT
                 /\ zpc' = zpc + 1
                 /\ halted' = (zpc + 1 >= MaxZero)
                 /\ UNCHANGED lastEmitPos
            ELSE \* 前進: カウンタ reset、last_emit_pos 更新
                 /\ zpc' = 0
                 /\ lastEmitPos' = newpos
                 /\ UNCHANGED halted

\* EOF 到達で HALT (全入力を消費し、次のマッチが無い状態)。
EofHalt ==
    /\ ~halted
    /\ pos = InputLen
    /\ halted' = TRUE
    /\ UNCHANGED <<pos, lastEmitPos, zpc>>

Next ==
    \/ Emit
    \/ EofHalt
    \/ (halted /\ UNCHANGED vars)   \* HALT 後はスタッタ

\* 弱公平性: 非 halt 状態で Emit/EofHalt が可能なら、いつか必ず実行される。
\* これがないと「何もしない」無限スタッタで停止性を偽装できてしまう。
Spec == Init /\ [][Next]_vars /\ WF_vars(Emit) /\ WF_vars(EofHalt)

(*---------------------------- 安全性の不変条件 ----------------------------*)

TypeOK ==
    /\ pos \in 0..InputLen
    /\ lastEmitPos \in 0..InputLen
    /\ zpc \in 0..MaxZero
    /\ halted \in BOOLEAN

\* ゼロ進捗カウンタは上限を超えない (超える前に HALT する)。
ZpcBounded == zpc <= MaxZero

Safety == TypeOK /\ ZpcBounded

(*---------------------------- 停止性 (liveness) ---------------------------*)

\* [核心] いかなる実行も必ず HALT に到達する = 無限ループしない。
Termination == <>halted
=============================================================================
