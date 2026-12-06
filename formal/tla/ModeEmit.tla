-------------------------------- MODULE ModeEmit --------------------------------
(*****************************************************************************)
(* 複数モードをまたぐ PUSH_MODE / POP_MODE / EMIT の相互作用の形式仕様。    *)
(*                                                                           *)
(* ModeStack.tla はモードスタック単体の安全性を検査するが、本仕様は          *)
(* EMIT を任意に interleave させても                                         *)
(*   (1) モードスタックの整合性が保たれる (EMIT が mode 状態を壊さない)      *)
(*   (2) モードのネスト構造が常に well-formed である                        *)
(* ことを検証する。文字列モードのような入れ子レキシングの健全性の核。        *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_push_mode / op_pop_mode / op_emit *)
(*   crates/lexer_kit_core/src/types.rs    VmState.mode / mode_sp / mode_stack  *)
(*   docs/ir-spec.ja.md §6.3                                                 *)
(*****************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS
    Modes,        \* モードIDの有限集合
    DefaultMode,  \* 初期/最下層モード (実装の default mode)
    MaxDepth      \* MAX_MODE_STACK

ASSUME DefaultMode \in Modes
ASSUME MaxDepth \in Nat /\ MaxDepth > 0

VARIABLES
    mode,       \* VmState.mode
    modeSp,     \* VmState.mode_sp
    modeStack,  \* 有効なスタック内容 (長さ = modeSp)
    emitLog,    \* 発行トークンに付与した発行時モードの列 (EMIT の観測)
    halted      \* overflow 停止

vars == <<mode, modeSp, modeStack, emitLog, halted>>

\* PUSH_MODE (ModeStack.tla と同一のガード付きロジック)
Push(m) ==
    /\ ~halted
    /\ IF modeSp >= MaxDepth
       THEN /\ halted' = TRUE
            /\ UNCHANGED <<mode, modeSp, modeStack, emitLog>>
       ELSE /\ modeStack' = Append(modeStack, mode)
            /\ modeSp'    = modeSp + 1
            /\ mode'      = m
            /\ UNCHANGED <<emitLog, halted>>

\* POP_MODE
Pop ==
    /\ ~halted
    /\ IF modeSp > 0
       THEN /\ modeSp'    = modeSp - 1
            /\ mode'      = modeStack[modeSp]
            /\ modeStack' = SubSeq(modeStack, 1, modeSp - 1)
            /\ UNCHANGED <<emitLog, halted>>
       ELSE UNCHANGED vars

\* EMIT: モード状態には一切触れず、現モードをログに記録するだけ。
\* この「EMIT が mode/mode_sp/mode_stack を変えない」ことが検証対象の一部。
Emit ==
    /\ ~halted
    /\ emitLog' = Append(emitLog, mode)
    /\ UNCHANGED <<mode, modeSp, modeStack, halted>>

Init ==
    /\ mode = DefaultMode
    /\ modeSp = 0
    /\ modeStack = << >>
    /\ emitLog = << >>
    /\ halted = FALSE

Next ==
    \/ \E m \in Modes : Push(m)
    \/ Pop
    \/ Emit
    \/ (halted /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

(*---------------------------- 安全性の不変条件 ----------------------------*)

TypeOK ==
    /\ mode \in Modes
    /\ modeSp \in 0..MaxDepth
    /\ modeStack \in Seq(Modes)
    /\ emitLog \in Seq(Modes)
    /\ halted \in BOOLEAN

\* EMIT を interleave してもスタック整合性 (Len = mode_sp) が保たれる。
StackConsistency == Len(modeStack) = modeSp

BoundedDepth == modeSp <= MaxDepth

\* [核心] モードのネストは常に well-formed:
\*   スタックが空なら現モードは必ず default に戻っている。
EmptyIsDefault == (modeSp = 0) => (mode = DefaultMode)

\*   スタックが非空なら、その最下層は必ず default である
\*   (最初の PUSH は必ず default から行われるため)。
BottomIsDefault == (modeSp > 0) => (modeStack[1] = DefaultMode)

\* 発行トークンは全て有効なモードで発行された (EMIT がモードを壊していない証跡)。
EmitInValidMode == \A i \in DOMAIN emitLog : emitLog[i] \in Modes

Safety ==
    /\ TypeOK
    /\ StackConsistency
    /\ BoundedDepth
    /\ EmptyIsDefault
    /\ BottomIsDefault
    /\ EmitInValidMode

\* 状態制約: emitLog を有限長に抑え、状態空間を有界にする。
\* (安全性は emitLog の長さに依存しないため、短い接頭辞で網羅すれば十分)
StateBound == Len(emitLog) <= 3
=============================================================================
