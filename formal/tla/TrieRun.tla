--------------------------------- MODULE TrieRun --------------------------------
(*****************************************************************************)
(* LITERAL_TRIE_RUN / trie::run の最長一致・先勝ちの形式仕様。              *)
(*                                                                           *)
(* trie::run は root から入力バイトを 1 つずつ辿り (各ノードで当該バイトの    *)
(* エッジは高々1本 = 決定的)、action を持つ終端ノードを通過するたびに best を *)
(* 「より長い、同長なら order 小」で更新する。返り値は best。本仕様は、この   *)
(* 逐次 best 追跡が、独立に定義した「入力の最長 literal 接頭辞」と全入力で    *)
(* 一致することを検査する。                                                  *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/trie.rs  trie::run:                          *)
(*       エッジ探索 = 決定的遷移, action!=0xFFFFFFFF = 終端,                 *)
(*       best 更新 = pos>b.length || (pos==b.length && order<b.order)         *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_literal_trie_run /            *)
(*       op_literal_trie_commit                                              *)
(*   docs/ir-spec.ja.md §6.2 (LITERAL_TRIE_RUN)                              *)
(*                                                                           *)
(* 注: trie は literal 集合 L で表現する。trie ノード = L の全接頭辞。        *)
(* エッジの有無 = 「次の接頭辞が trie ノードとして存在するか」で表現する。    *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

VARIABLES input
vars == << input >>

Alphabet == {"a", "b", "c", "x"}
MaxLen == 4

(* ---- 検査対象の trie: literal "a"(len1) と "abc"(len3) ----              *)
(*   "ab" は非終端 (action 無し)。"abc" を辿る途中の "ab" ではマッチしない。 *)
(*   最長一致の要: "abx" は "ab" で行き止まり → 最長 literal は "a"(len1)。   *)
L1 == [w |-> << "a" >>,           order |-> 5, action |-> 10]
L2 == [w |-> << "a", "b", "c" >>, order |-> 1, action |-> 30]
Literals == {L1, L2}

LitWords == { l.w : l \in Literals }
Prefixes(w) == { SubSeq(w, 1, k) : k \in 0..Len(w) }
AllPrefixes == UNION { Prefixes(l.w) : l \in Literals }   \* = trie の全ノード
LookupLit(w) == CHOOSE l \in Literals : l.w = w

NoOrder == 999
NoMatch == [len |-> -1, order |-> NoOrder, action |-> -1]   \* None

\* best 更新条件 (trie.rs の should_update と同一)
ShouldUpdate(best, len, order) ==
    \/ best.len = -1
    \/ len > best.len
    \/ (len = best.len /\ order < best.order)

(*---------- 実装 trie::run の忠実なモデル ----------*)

RECURSIVE Walk(_, _)
Walk(pos, best) ==   \* pos: これまで辿った深さ, best: 現時点の最良マッチ
    IF pos >= Len(input) THEN best
    ELSE LET nextPrefix == SubSeq(input, 1, pos + 1)
         IN IF nextPrefix \notin AllPrefixes
            THEN best   \* 当該バイトのエッジ無し → break
            ELSE LET best2 ==
                       IF nextPrefix \in LitWords   \* 終端ノード (action あり)
                       THEN LET l == LookupLit(nextPrefix)
                            IN IF ShouldUpdate(best, pos + 1, l.order)
                               THEN [len |-> pos + 1, order |-> l.order, action |-> l.action]
                               ELSE best
                       ELSE best
                 IN Walk(pos + 1, best2)

AlgMatch == Walk(0, NoMatch)

(*---------- 宣言的な参照仕様 (ground truth) ----------*)

MaxOf(S) == CHOOSE x \in S : \A y \in S : y <= x

\* 入力の最長 literal 接頭辞。無ければ None。
RefLen ==
    LET cand == { k \in 1..Len(input) : SubSeq(input, 1, k) \in LitWords }
    IN IF cand = {} THEN -1 ELSE MaxOf(cand)

RefMatch ==
    IF RefLen = -1 THEN NoMatch
    ELSE LET l == LookupLit(SubSeq(input, 1, RefLen))
         IN [len |-> RefLen, order |-> l.order, action |-> l.action]

(*---------- 全入力を網羅生成する状態機械 ----------*)

Init == input = << >>
Grow == Len(input) < MaxLen /\ \E b \in Alphabet : input' = Append(input, b)
Done == Len(input) >= MaxLen /\ UNCHANGED input
Next == Grow \/ Done
Spec == Init /\ [][Next]_vars

(*---------- 検証したい不変条件 ----------*)

TypeOK == input \in Seq(Alphabet)

\* [核心] trie::run の逐次 best 追跡は、最長 literal 接頭辞の参照仕様と
\* 長さ・order・action すべてで一致する (最長一致 + 正しい order/action の返却)。
TrieCorrect == AlgMatch = RefMatch

Correctness ==
    /\ TypeOK
    /\ TrieCorrect
=============================================================================
