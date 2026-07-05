----------------------------- MODULE ScanEscapeCase1 ----------------------------
(*****************************************************************************)
(* scan_until_escape の Case 1 (escape が close で「始まる」形態) と          *)
(* 複数バイト close の正しさの形式仕様。                                     *)
(*                                                                           *)
(* ScanUntil.tla は Case 2 (escape が close で終わる, 例 \") と単バイト close *)
(* を検査した。本仕様はその補完として、                                      *)
(*   - close が複数バイト (例: "{[")                                         *)
(*   - escape が close で始まる (例: "{[{]}" = close "{[" + "{]}")            *)
(* を検査する。close にヒットしたとき、それが escape 列の先頭であれば escape  *)
(* 全体を飛ばして継続する。                                                  *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   ext/lexer_kit_rust/src/dfa.rs  scan_until_escape (Case 1):             *)
(*       if escape.starts_with(close)                                        *)
(*          && hit + escape.len() <= bytes.len()                             *)
(*          && bytes[hit..hit+escape.len()] == escape                        *)
(*       then pos = hit + escape.len(); continue                             *)
(*   docs/ir-spec.ja.md §6.2                                                 *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

VARIABLES input
vars == << input >>

Alphabet == {"o", "p", "z", "a"}   \* "o","p"=close "{[" の代役, "z"=escape 尾部
MaxLen == 5

\* close = <<"o","p">> (複数バイト)。escape = <<"o","p","z">> (close で始まる)。
Close  == << "o", "p" >>
Escape == << "o", "p", "z" >>

\* pos (1-indexed) から delim が完全一致するか
MatchAt(seq, pos, delim) ==
    /\ pos >= 1
    /\ pos + Len(delim) - 1 <= Len(seq)
    /\ SubSeq(seq, pos, pos + Len(delim) - 1) = delim

MinOf(S) == CHOOSE x \in S : \A y \in S : x <= y

(*---------- 宣言的な参照仕様 (ground truth) ----------*)

\* Case 1: close ヒット位置 hit(0-indexed) が escape 列の先頭であればエスケープ。
IsEscapedC1(seq, hit) == MatchAt(seq, hit + 1, Escape)

\* 最初の「非エスケープ」close 出現位置 (0-indexed)。無ければ Len。
FirstNonEscapedSpec(seq) ==
    LET hits == { i \in 0..Len(seq) :
                    MatchAt(seq, i + 1, Close) /\ ~IsEscapedC1(seq, i) }
    IN IF hits = {} THEN Len(seq) ELSE MinOf(hits)

(*---------- 実装アルゴリズムの忠実なモデル ----------*)

\* scan_until: pos から close の最初の一致 (複数バイト対応)。
RECURSIVE ScanAlg(_, _)
ScanAlg(seq, pos) ==
    IF pos > Len(seq) - Len(Close) THEN Len(seq)
    ELSE IF MatchAt(seq, pos + 1, Close) THEN pos
         ELSE ScanAlg(seq, pos + 1)

\* scan_until_escape (dfa.rs Case 1): close ヒットが escape の先頭なら
\* escape 全体を飛ばして継続、そうでなければ確定。
RECURSIVE ScanEscAlg(_, _)
ScanEscAlg(seq, pos) ==
    IF pos > Len(seq) - Len(Close) THEN Len(seq)
    ELSE LET hit == ScanAlg(seq, pos)
         IN IF hit >= Len(seq) THEN Len(seq)
            ELSE IF IsEscapedC1(seq, hit)
                 THEN ScanEscAlg(seq, hit + Len(Escape))  \* escape 全体を飛ばす
                 ELSE hit

(*---------- 全入力を網羅生成する状態機械 ----------*)

Init == input = << >>
Grow == Len(input) < MaxLen /\ \E b \in Alphabet : input' = Append(input, b)
Done == Len(input) >= MaxLen /\ UNCHANGED input
Next == Grow \/ Done
Spec == Init /\ [][Next]_vars

(*---------- 検証したい不変条件 ----------*)

TypeOK == input \in Seq(Alphabet)

\* [核心] Case 1 + 複数バイト close のアルゴリズムは、
\* 「最初の非エスケープ close 出現」仕様と全入力で一致する。
ScanEscCorrect == ScanEscAlg(input, 0) = FirstNonEscapedSpec(input)

InBounds == ScanEscAlg(input, 0) \in 0..Len(input)

Correctness ==
    /\ TypeOK
    /\ ScanEscCorrect
    /\ InBounds
=============================================================================
