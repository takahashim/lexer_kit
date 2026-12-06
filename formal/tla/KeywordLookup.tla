------------------------------ MODULE KeywordLookup -----------------------------
(*****************************************************************************)
(* LexerKit の KEYWORD_LOOKUP による pending token 解決の正しさの形式仕様。 *)
(*                                                                           *)
(* IDENT などをマッチした後 KEYWORD_LOOKUP でマッチ文字列を予約語表に照合し、*)
(* 続く EMIT が「予約語ならその token_id、そうでなければ base_token_id」を    *)
(* 発行する仕組みを検証する。                                                *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_keyword_lookup:                *)
(*       pending = 表に一致すれば entry.token_id、無ければ base_token_id      *)
(*       has_pending = true (先頭一致で break = 先勝ち)                       *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_emit / op_emit_and_jump:       *)
(*       token_id = has_pending ? pending_token_id : arg                      *)
(*       発行で has_pending = false (pending を 1 回だけ消費)                 *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_emit_skip:                     *)
(*       pending を消費しない (EMIT_SKIP をまたいで pending は生き残る)       *)
(*   docs/ir-spec.ja.md §6.2                                                 *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, TLC

\* ---- 予約語表 (TLC の .cfg は関数/レコードを扱えないためここで定義) ----
Base    == 8                              \* base_token_id = IDENT
Keywords == ("if" :> 10) @@ ("while" :> 11)  \* "if"->IF, "while"->WHILE
Texts   == {"if", "while", "foo"}         \* マッチしうる文字列 ("foo" は非予約語)
UserArgs == {8, 12}                        \* pending 無しの EMIT が使う arg
NoText  == "<none>"

\* 参照仕様: マッチ文字列 t が解決すべき token_id
Resolve(t) == IF t \in DOMAIN Keywords THEN Keywords[t] ELSE Base

VARIABLES
    hasPending,   \* VmState.has_pending_token
    pendingId,    \* VmState.pending_token_id
    curText,      \* 現 pending を生んだマッチ文字列 (無ければ NoText)
    lastEmit      \* 直近の EMIT 結果 [id, viaPending, text]

vars == <<hasPending, pendingId, curText, lastEmit>>

Init ==
    /\ hasPending = FALSE
    /\ pendingId = 0
    /\ curText = NoText
    /\ lastEmit = [id |-> 0, viaPending |-> FALSE, text |-> NoText]

\* KEYWORD_LOOKUP: マッチ文字列 t を照合し pending を確定
Lookup(t) ==
    /\ pendingId' = Resolve(t)
    /\ hasPending' = TRUE
    /\ curText' = t
    /\ UNCHANGED lastEmit

\* EMIT: pending があればそれを発行して消費、無ければ arg を発行
Emit(arg) ==
    /\ LET id == IF hasPending THEN pendingId ELSE arg
       IN lastEmit' = [id |-> id, viaPending |-> hasPending, text |-> curText]
    /\ hasPending' = FALSE
    /\ curText' = NoText          \* pending を消費
    /\ UNCHANGED pendingId

\* EMIT_SKIP: pending を消費しない (mark 更新のみ = ここでは状態不変)
EmitSkip ==
    /\ UNCHANGED vars

Next ==
    \/ \E t \in Texts : Lookup(t)
    \/ \E a \in UserArgs : Emit(a)
    \/ EmitSkip

Spec == Init /\ [][Next]_vars

(*---------------------------- 検証したい不変条件 --------------------------*)

TypeOK ==
    /\ hasPending \in BOOLEAN
    /\ pendingId \in Nat
    /\ curText \in Texts \cup {NoText}
    /\ lastEmit.id \in Nat
    /\ lastEmit.viaPending \in BOOLEAN
    /\ lastEmit.text \in Texts \cup {NoText}

\* [核心1] pending が有効な間、その id は常にマッチ文字列の参照解決に一致する。
\* これが KEYWORD_LOOKUP の解決ロジックの正しさそのもの。
PendingConsistent ==
    (hasPending /\ curText # NoText) => pendingId = Resolve(curText)

\* [核心2] pending 経由で発行されたトークンは、必ず参照解決の結果である。
\* すなわち予約語は予約語トークンとして、非予約語は base(IDENT) として発行される。
EmitCorrect ==
    (lastEmit.viaPending /\ lastEmit.text # NoText)
        => lastEmit.id = Resolve(lastEmit.text)

Correctness ==
    /\ TypeOK
    /\ PendingConsistent
    /\ EmitCorrect
=============================================================================
