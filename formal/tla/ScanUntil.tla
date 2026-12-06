-------------------------------- MODULE ScanUntil -------------------------------
(*****************************************************************************)
(* SCAN_UNTIL / SCAN_UNTIL_ESCAPE のデリミタ探索の正しさの形式仕様。        *)
(*                                                                           *)
(* 実装の逐次アルゴリズム (memchr で先頭バイトを探し、残りを照合、不一致なら *)
(* 1 進める) を忠実にモデル化し、独立に定義した宣言的仕様                    *)
(*   - scan_until:        最初の delim 出現位置 (無ければ末尾)               *)
(*   - scan_until_escape: 最初の「非エスケープ」delim 出現位置              *)
(* と全入力で一致することを検査する。マルチバイト照合や escape スキップの    *)
(* 境界処理はバグの温床であり、宣言仕様との突き合わせで正しさを保証する。    *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   crates/lexer_kit_core/src/dfa.rs  scan_until / scan_until_escape        *)
(*   crates/lexer_kit_core/src/opcodes.rs  op_scan_until / op_scan_until_escape *)
(*   docs/ir-spec.ja.md §6.2                                                 *)
(*                                                                           *)
(* 注: 本仕様は「escape が close で終わる」形態 (例: close=" escape=\\")の    *)
(* エスケープを検査する (実装 dfa.rs の Case 2)。単バイト close を用いる。    *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

Alphabet == {"a", "q", "e"}   \* "q"=close(引用符 " の代役), "e"=escape 前置文字(\ の代役)
MaxLen == 4

\* close デリミタ = <<"q">> (単バイト)。escape 列 = <<"e","q">> (close で終わる, 例: \")
Close  == << "q" >>
Escape == << "e", "q" >>

\* pos (1-indexed) から delim が完全一致するか
MatchAt(seq, pos, delim) ==
    /\ pos >= 1
    /\ pos + Len(delim) - 1 <= Len(seq)
    /\ SubSeq(seq, pos, pos + Len(delim) - 1) = delim

(*---------- 宣言的な参照仕様 (ground truth) ----------*)

MinOf(S) == CHOOSE x \in S : \A y \in S : x <= y

\* scan_until の仕様: 最初の close 出現の開始位置 (0-indexed)。無ければ Len。
FirstMatchSpec(seq, delim) ==
    LET hits == { i \in 0..Len(seq) : MatchAt(seq, i + 1, delim) }
    IN IF hits = {} THEN Len(seq) ELSE MinOf(hits)

\* scan_until_escape の仕様: 最初の「非エスケープ」close 出現位置 (0-indexed)。
\* close が escape 列の末尾として現れる場合はエスケープ扱いで飛ばす。
\* (dfa.rs Case 2: escape.ends_with(close) かつ hit の直前が escape 前置)
IsEscaped(seq, hit) ==
    LET prefixLen == Len(Escape) - Len(Close)   \* escape の close 以外の前置長
    IN /\ prefixLen > 0
       /\ hit - prefixLen >= 0
       /\ MatchAt(seq, hit - prefixLen + 1, Escape)

FirstNonEscapedSpec(seq) ==
    LET hits == { i \in 0..Len(seq) :
                    MatchAt(seq, i + 1, Close) /\ ~IsEscaped(seq, i) }
    IN IF hits = {} THEN Len(seq) ELSE MinOf(hits)

(*---------- 実装アルゴリズムの忠実なモデル ----------*)

\* scan_until のアルゴリズム: pos から close の最初の一致を線形探索。
\* (実装は memchr で先頭バイトを探すが、探索結果=最初の一致位置は同一)
RECURSIVE ScanAlg(_, _)
ScanAlg(seq, pos) ==   \* pos は 0-indexed の探索開始位置
    IF pos > Len(seq) - Len(Close) THEN Len(seq)
    ELSE IF MatchAt(seq, pos + 1, Close) THEN pos
         ELSE ScanAlg(seq, pos + 1)

\* scan_until_escape のアルゴリズム (dfa.rs Case 2 相当):
\* close を見つけるたびエスケープか判定し、エスケープなら close の後ろへ進んで継続。
RECURSIVE ScanEscAlg(_, _)
ScanEscAlg(seq, pos) ==
    IF pos > Len(seq) - Len(Close) THEN Len(seq)
    ELSE LET hit == ScanAlg(seq, pos)
         IN IF hit >= Len(seq) THEN Len(seq)
            ELSE IF IsEscaped(seq, hit)
                 THEN ScanEscAlg(seq, hit + Len(Close))  \* エスケープ: close の後ろへ
                 ELSE hit                                 \* 非エスケープ: 確定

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

\* [核心1] scan_until のアルゴリズムは「最初の close 出現」仕様と一致する。
ScanCorrect == ScanAlg(input, 0) = FirstMatchSpec(input, Close)

\* [核心2] scan_until_escape のアルゴリズムは「最初の非エスケープ close」仕様と一致する。
ScanEscCorrect == ScanEscAlg(input, 0) = FirstNonEscapedSpec(input)

\* 返り値は常に入力境界内。
InBounds ==
    /\ ScanAlg(input, 0) \in 0..Len(input)
    /\ ScanEscAlg(input, 0) \in 0..Len(input)

Correctness ==
    /\ TypeOK
    /\ ScanCorrect
    /\ ScanEscCorrect
    /\ InBounds
=============================================================================
