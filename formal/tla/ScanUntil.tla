-------------------------------- MODULE ScanUntil -------------------------------
(*****************************************************************************)
(* 区切りの探索 (docs/semantics.ja.md 4.4 節の scan) と、実装の逐次アルゴリズム *)
(* (dfa.rs の scan_until / scan_until_escape) が一致することの形式仕様。       *)
(*                                                                           *)
(* 参照仕様 Scan は 4.4 節の scan(c, e, s, p) をそのまま写したもので、s = 0   *)
(* (区切りを探す範囲の始め、scan_until では開き区切りの直後) とする。         *)
(* 実装のモデル ScanEscAlg は、close の最初の出現を探し、escape の2つの形     *)
(* (close で始まる、close で終わる) を実装と同じ順で調べる。                  *)
(*                                                                           *)
(* close と escape の組を複数まとめて検査する。                              *)
(*   - escape なし (scan_until)、単バイトと複数バイトの close                 *)
(*   - close で終わる escape (\" 形)、close が重なる場合を含む               *)
(*   - close で始まる escape ({[{]} 形)、複数バイトの close                  *)
(*   - close で始まり close で終わる escape ('' 形)、close が重なる場合を含む  *)
(* 「最初の、エスケープでない close」という定義は、close が重なると 4.4 節と *)
(* 違う (scan は escape を飛ばした先から探す)。重なる組はその違いを捕まえる。 *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/dfa.rs      scan_until / scan_until_escape      *)
(*   crates/lexer_kit_core/src/opcodes.rs  scan_until_end (SCAN_UNTIL_MATCH,  *)
(*       SCAN_UNTIL_UNCLOSED)、op_scan_until / op_scan_until_escape (delimited) *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

Alphabet == {"a", "b"}
MaxLen == 8
NotFound == -1

Configs ==
  { [c |-> <<"a">>,           e |-> << >>],
    [c |-> <<"a", "b">>,      e |-> << >>],
    [c |-> <<"a">>,           e |-> <<"b", "a">>],
    [c |-> <<"a", "a">>,      e |-> <<"b", "a", "a">>],
    [c |-> <<"a", "b">>,      e |-> <<"a", "b", "b">>],
    [c |-> <<"a">>,           e |-> <<"a", "a">>],
    [c |-> <<"a", "a">>,      e |-> <<"a", "a", "a">>],
    [c |-> <<"a", "b">>,      e |-> <<"a", "b", "a", "b">>],
    [c |-> <<"a", "b", "a">>, e |-> <<"a", "b", "a", "b", "a">>],
    [c |-> <<"a", "a">>,      e |-> <<"a", "a", "b", "a", "a">>],
    [c |-> <<"a">>,           e |-> <<"a", "b", "a">>] }

\* seq の 0 始まりの位置 i から d が現れるか
MatchAt(seq, i, d) ==
    /\ i >= 0
    /\ i + Len(d) <= Len(seq)
    /\ SubSeq(seq, i + 1, i + Len(d)) = d

StartsWith(e, c) == Len(e) >= Len(c) /\ SubSeq(e, 1, Len(c)) = c
EndsWith(e, c)   == Len(e) >= Len(c) /\ SubSeq(e, Len(e) - Len(c) + 1, Len(e)) = c

MinOf(S) == CHOOSE x \in S : \A y \in S : x <= y

(*---------- 参照仕様: semantics.ja.md 4.4 節の scan(c, e, 0, p) ----------*)

RECURSIVE Scan(_, _, _, _)
Scan(seq, c, e, p) ==
    LET hits == { h \in p..Len(seq) : MatchAt(seq, h, c) }
    IN IF hits = {} THEN NotFound
       ELSE LET h == MinOf(hits)
                q == Len(e) - Len(c)
            IN IF e # << >> /\ StartsWith(e, c) /\ MatchAt(seq, h, e)
               THEN Scan(seq, c, e, h + Len(e))
               ELSE IF e # << >> /\ EndsWith(e, c) /\ h - q >= 0 /\ MatchAt(seq, h - q, e)
               THEN Scan(seq, c, e, h + Len(c))
               ELSE h

(*---------- 実装アルゴリズムのモデル (dfa.rs) ----------*)

\* scan_until: pos から close の最初の一致。なければ Len(seq)。
RECURSIVE FirstHit(_, _, _)
FirstHit(seq, c, pos) ==
    IF pos + Len(c) > Len(seq) THEN Len(seq)
    ELSE IF MatchAt(seq, pos, c) THEN pos
         ELSE FirstHit(seq, c, pos + 1)

\* scan_until_escape: close を見つけるたびに、Case 1 (escape が close で始まる)、
\* Case 2 (escape が close で終わる) の順に調べる。escape が空なら scan_until と同じ。
RECURSIVE ScanEscAlg(_, _, _, _)
ScanEscAlg(seq, c, e, pos) ==
    IF pos >= Len(seq) THEN NotFound
    ELSE LET hit == FirstHit(seq, c, pos)
             q == Len(e) - Len(c)
         IN IF hit >= Len(seq) THEN NotFound
            ELSE IF e # << >> /\ StartsWith(e, c) /\ hit + Len(e) <= Len(seq) /\ MatchAt(seq, hit, e)
            THEN ScanEscAlg(seq, c, e, hit + Len(e))
            ELSE IF e # << >> /\ Len(e) > Len(c) /\ EndsWith(e, c) /\ hit >= q /\ MatchAt(seq, hit - q, e)
            THEN ScanEscAlg(seq, c, e, hit + Len(c))
            ELSE hit

(*---------- 全入力を網羅生成するための状態機械 ----------*)

VARIABLES input
vars == << input >>

Init == input = << >>
Grow == Len(input) < MaxLen /\ \E b \in Alphabet : input' = Append(input, b)
Done == Len(input) >= MaxLen /\ UNCHANGED input
Next == Grow \/ Done
Spec == Init /\ [][Next]_vars

(*---------- 検証したい不変条件 ----------*)

TypeOK == input \in Seq(Alphabet)

\* [核心] どの close と escape の組でも、実装のアルゴリズムは 4.4 節の scan と一致する。
ScanCorrect == \A cfg \in Configs : ScanEscAlg(input, cfg.c, cfg.e, 0) = Scan(input, cfg.c, cfg.e, 0)

\* 見つかった位置は入力の中にあり、そこに close がある。
InBounds ==
    \A cfg \in Configs :
        LET h == Scan(input, cfg.c, cfg.e, 0)
        IN h = NotFound \/ MatchAt(input, h, cfg.c)

Correctness ==
    /\ TypeOK
    /\ ScanCorrect
    /\ InBounds
=============================================================================
