------------------------------- MODULE SwitchByte -------------------------------
(*****************************************************************************)
(* SWITCH_BYTE (バイト値ディスパッチ) の健全性の形式仕様。                  *)
(*                                                                           *)
(* op_switch_byte は現在バイトでジャンプ表を引き (EOF なら default_offset)、  *)
(* validate_jump を通して ip を更新する。ジャンプ表は不正なシリアライズ      *)
(* データに由来する任意のオフセットを含みうるが、validate_jump のガードに    *)
(* より「ip は常に有効な命令位置を指すか、さもなくば HALT する」ことを検査。  *)
(* これは境界外ジャンプ (未定義動作) を防ぐ安全性の核。                      *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_switch_byte:                   *)
(*       target = current_byte ? lookup[byte] : default_offset,             *)
(*       validate_jump(target) が HALT を返せば停止, さもなくば ip = target   *)
(*   crates/lexer_kit_core/src/opcodes.rs  validate_jump:                    *)
(*       target < instructions.len() なら Continue, さもなくば Halt           *)
(*   crates/lexer_kit_core/src/types.rs  JumpTable                           *)
(*     (lookup[256], default_offset)                                         *)
(*   docs/ir-spec.ja.md §6.2 (SWITCH_BYTE)                                    *)
(*****************************************************************************)
EXTENDS Naturals, TLC

InstrCount == 5     \* 命令数。有効な ip は 0..InstrCount-1

Bytes == {0, 1, 2}  \* 入力バイト値 (小さく網羅)

\* ジャンプ表: 一部は有効な命令位置、byte 2 は範囲外 (99) で不正データを模す。
\* validate_jump のガードがこの不正オフセットを HALT に変えることを検査する。
Lookup == (0 :> 3) @@ (1 :> 4) @@ (2 :> 99)

DefaultOffset == 2  \* EOF 時のジャンプ先 (有効)

VARIABLES ip, halted
vars == << ip, halted >>

Init ==
    /\ ip = 0            \* SWITCH_BYTE 命令の位置 (有効)
    /\ halted = FALSE

\* validate_jump: 有効なら target へ、さもなくば HALT。
Jump(target) ==
    IF target < InstrCount
    THEN /\ ip' = target
         /\ halted' = FALSE
    ELSE /\ halted' = TRUE
         /\ UNCHANGED ip

\* SWITCH_BYTE ディスパッチ (現在バイトあり)
DispatchByte ==
    /\ ~halted
    /\ \E b \in Bytes : Jump(Lookup[b])

\* SWITCH_BYTE ディスパッチ (EOF: default_offset を使う)
DispatchEof ==
    /\ ~halted
    /\ Jump(DefaultOffset)

Next ==
    \/ DispatchByte
    \/ DispatchEof
    \/ (halted /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

(*---------------------------- 検証したい不変条件 --------------------------*)

TypeOK ==
    /\ ip \in 0..(InstrCount - 1)
    /\ halted \in BOOLEAN

\* [核心] ディスパッチ後、ip は常に有効な命令位置を指すか、HALT している。
\* 不正なジャンプ表 (byte 2 -> 99) を与えても境界外 ip は生じない。
DispatchSound == ~halted => ip \in 0..(InstrCount - 1)

Safety ==
    /\ TypeOK
    /\ DispatchSound
=============================================================================
