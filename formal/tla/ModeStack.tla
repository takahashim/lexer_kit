-------------------------------- MODULE ModeStack --------------------------------
(*****************************************************************************)
(* LexerKit のモードスタック (PUSH_MODE / POP_MODE) の形式仕様。            *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_push_mode / op_pop_mode        *)
(*   crates/lexer_kit_core/src/types.rs    VmState.mode / mode_sp / mode_stack  *)
(*   docs/ir-spec.ja.md §6.3 モード遷移                                      *)
(*                                                                           *)
(* 実装の要点をそのままモデル化する:                                        *)
(*   - mode_stack は固定長配列 [u16; MAX_MODE_STACK], mode_sp はスタックポインタ *)
(*   - PUSH: mode_sp >= MAX なら "mode stack overflow" で HALT (UBにしない)  *)
(*           そうでなければ mode_stack[mode_sp]=mode; mode_sp++; mode=arg    *)
(*   - POP : mode_sp > 0 なら mode_sp--; mode=mode_stack[mode_sp]            *)
(*           空スタックでの POP はモードを変えず継続 (アンダーフローしない) *)
(*****************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS
    Modes,          \* モードIDの有限集合 (例 {0,1,2})。0 を default とみなす
    DefaultMode,    \* 初期モード (通常 0)
    MaxDepth        \* MAX_MODE_STACK。実装は 64。検査では小さい値で十分

ASSUME DefaultMode \in Modes
ASSUME MaxDepth \in Nat /\ MaxDepth > 0

VARIABLES
    mode,       \* 現在のモードID           (VmState.mode)
    modeSp,     \* スタックポインタ 0..MaxDepth (VmState.mode_sp)
    modeStack,  \* 有効なスタック内容 (長さ = modeSp) (VmState.mode_stack の [0,mode_sp)) *)
    halted      \* overflow で停止したか      (VmState.error / VmResult::Halt)

vars == <<mode, modeSp, modeStack, halted>>

(* PUSH_MODE m: 実装 op_push_mode に対応 *)
Push(m) ==
    /\ ~halted
    /\ IF modeSp >= MaxDepth
       THEN /\ halted' = TRUE                       \* overflow → 明示的 HALT
            /\ UNCHANGED <<mode, modeSp, modeStack>>
       ELSE /\ modeStack' = Append(modeStack, mode) \* mode_stack[mode_sp] = mode
            /\ modeSp'    = modeSp + 1              \* mode_sp++
            /\ mode'      = m                        \* mode = arg
            /\ UNCHANGED halted

(* POP_MODE: 実装 op_pop_mode に対応 *)
Pop ==
    /\ ~halted
    /\ IF modeSp > 0
       THEN /\ modeSp'    = modeSp - 1                       \* mode_sp--
            /\ mode'      = modeStack[modeSp]                \* mode = mode_stack[mode_sp]
            /\ modeStack' = SubSeq(modeStack, 1, modeSp - 1) \* 論理的なスタック縮小
            /\ UNCHANGED halted
       ELSE UNCHANGED <<mode, modeSp, modeStack, halted>>    \* 空 POP は no-op

Init ==
    /\ mode      = DefaultMode
    /\ modeSp    = 0
    /\ modeStack = << >>
    /\ halted    = FALSE

Next ==
    \/ \E m \in Modes : Push(m)
    \/ Pop
    \/ (halted /\ UNCHANGED vars)   \* HALT 後はスタッタ (デッドロック回避)

Spec == Init /\ [][Next]_vars

(*---------------------------- 安全性の不変条件 ----------------------------*)

\* 型の健全性: 各変数が想定の範囲に収まる
TypeOK ==
    /\ mode \in Modes
    /\ modeSp \in 0..MaxDepth
    /\ modeStack \in Seq(Modes)
    /\ halted \in BOOLEAN

\* [核心] 配列表現の整合性: 論理スタック長は常に mode_sp と一致する。
\* これが破れることは mode_stack[mode_sp] の境界外アクセス (UB) を意味する。
StackConsistency == Len(modeStack) = modeSp

\* アンダーフローしない: mode_sp は決して 0 未満にならない (u8 の wrap も起きない)
NoUnderflow == modeSp >= 0

\* オーバーフローで境界を越えない: mode_sp は MAX を超えない
BoundedDepth == modeSp <= MaxDepth

Safety ==
    /\ TypeOK
    /\ StackConsistency
    /\ NoUnderflow
    /\ BoundedDepth
=============================================================================
