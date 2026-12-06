------------------------------- MODULE TokenSpans -------------------------------
(*****************************************************************************)
(* LexerKit が発行するトークンのバイト範囲 (span) が                        *)
(*   - 入力境界内に収まり (in-bounds)                                       *)
(*   - 互いに重複せず、位置順に単調増加する (non-overlapping, monotone)     *)
(*   - ユーザーに渡る span は長さ > 0 である (length filter)                *)
(* ことの形式仕様。                                                          *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_emit / op_emit_skip:          *)
(*       start = mark; length = pos - mark; mark = pos                       *)
(*   crates/lexer_kit_core/src/opcodes.rs  reset_pos_to_mark / op_commit_best: *)
(*       pos は mark 以上にしか動かない (pos >= mark を保つ)                 *)
(*   crates/lexer_kit_core/src/vm.rs  collect_tokens:                        *)
(*       emit.length > 0 のトークンのみユーザーに push (length フィルタ)    *)
(*   docs/ir-spec.ja.md §6.2                                                 *)
(*                                                                           *)
(* モデル: 1 モードでの逐次的な「マッチ → EMIT / EMIT_SKIP」の繰り返し。    *)
(*   - Match : pos を mark..InputLen の範囲で前進 (0 バイト消費も許す)            *)
(*   - Emit  : span [start=mark, len=pos-mark] を確定し mark=pos            *)
(*             len>0 のときだけ「発行済み列」に追加 (Rust の filter に対応)  *)
(*   - Skip  : mark=pos だけ更新し発行しない (skip:true トークン)           *)
(*****************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS
    InputLen         \* 入力バイト長。TLC では小さい値で網羅検査する

ASSUME InputLen \in Nat

VARIABLES
    pos,        \* VmState.pos
    mark,       \* VmState.mark (現トークンの開始位置)
    emitted     \* ユーザーに発行された span の列 (collect_tokens が push した列)

vars == <<pos, mark, emitted>>

Init ==
    /\ pos = 0
    /\ mark = 0
    /\ emitted = << >>

\* マッチ: pos を前進させる (0 バイト以上消費)。mark は動かさない。
\* SET_MATCH による pos=mark へのリセットも「消費0」に含まれる。
Match ==
    /\ \E newpos \in mark..InputLen :
         pos' = newpos
    /\ UNCHANGED <<mark, emitted>>

\* EMIT: span を確定。長さ>0 のものだけ発行列に追加 (Rust vm.rs の filter)。
Emit ==
    /\ LET span == [start |-> mark, len |-> pos - mark]
       IN emitted' = IF span.len > 0 THEN Append(emitted, span) ELSE emitted
    /\ mark' = pos
    /\ UNCHANGED pos

\* EMIT_SKIP: 発行せず mark だけ前進 (skip:true)。
Skip ==
    /\ mark' = pos
    /\ UNCHANGED <<pos, emitted>>

Next ==
    \/ Match
    \/ Emit
    \/ Skip

Spec == Init /\ [][Next]_vars

(*---------------------------- 安全性の不変条件 ----------------------------*)

TypeOK ==
    /\ pos \in 0..InputLen
    /\ mark \in 0..InputLen
    /\ emitted \in Seq([start : 0..InputLen, len : 1..InputLen])

\* [核心1] mark は pos を追い越さない。破れると length = pos - mark が
\* アンダーフロー (usize の wrap) する。実装は pos>=mark を常に保つ。
MarkLePos == mark <= pos

\* [核心2] 発行された全 span は入力境界内 (start >= 0, start+len <= InputLen)。
InBounds ==
    \A i \in DOMAIN emitted :
        /\ emitted[i].start >= 0
        /\ emitted[i].start + emitted[i].len <= InputLen

\* [核心3] 発行された span は長さ > 0 (Rust の length filter の帰結)。
PositiveLength ==
    \A i \in DOMAIN emitted : emitted[i].len > 0

\* [核心4] 隣接する span は重複しない: 次の開始 >= 前の終端。
\* mark' = pos かつ pos は単調非減少なので、次トークンの start(=mark) は
\* 前トークンの end(=start+len) 以上になる。skip があると隙間は空きうる (>=)。
NonOverlapping ==
    \A i \in DOMAIN emitted :
        (i + 1) \in DOMAIN emitted =>
            emitted[i].start + emitted[i].len <= emitted[i + 1].start

Safety ==
    /\ TypeOK
    /\ MarkLePos
    /\ InBounds
    /\ PositiveLength
    /\ NonOverlapping
=============================================================================
