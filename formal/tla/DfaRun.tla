--------------------------------- MODULE DfaRun ---------------------------------
(*****************************************************************************)
(* DFA 実行の決定性と最長一致 (maximal munch) の形式仕様。                  *)
(*                                                                           *)
(* 実装 DfaTable::run は開始状態から 1 バイトずつ遷移し、受理状態を通る      *)
(* たびに last_accept を更新、dead 状態で打ち切る。返り値は「最後に受理した  *)
(* 位置」= 最長の受理接頭辞。本仕様は、この逐次ループが独立に定義した宣言的  *)
(* な「最長受理接頭辞」と全入力で一致することを検査する。                    *)
(*                                                                           *)
(* 対応する実装:                                                             *)
(*   ext/lexer_kit_rust/src/dfa.rs  DfaTable::run:                           *)
(*       state=1 開始 (0=dead), 受理で last_accept 更新, dead で break,       *)
(*       開始状態が受理なら長さ0マッチ, 返り値は last_accept (=最長受理)      *)
(*   docs/ir-spec.ja.md §6.2 (DFA_RUN)                                       *)
(*                                                                           *)
(* 決定性: 遷移 Delta は (状態 x クラス) の関数であり、次状態は一意。         *)
(* これはモデル上、Delta を関数で表現していること自体が保証する。            *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

(* ---- 検査対象の具体 DFA: 正規表現 "a|abc" ----                          *)
(*   "a"(長さ1) と "abc"(長さ3) を受理するが "ab"(長さ2) は受理しない。      *)
(*   最長一致の要: 中間状態 3("ab") は非受理なので、"abx" では最長受理は      *)
(*   "a"(長さ1) に戻る。dead 打ち切り時も last_accept を失わないことを検査。  *)
(*   状態 0=dead, 1=start, 2=accept("a"), 3=非受理("ab"), 4=accept("abc")     *)
StartState == 1
DeadState  == 0
StateCount == 5
Accepting(s) == s = 2 \/ s = 4

\* バイトのクラス分け: 'a'->1, 'b'->2, 'c'->3, その他('x')->0
Alphabet == {"a", "b", "c", "x"}
Class(byte) == CASE byte = "a" -> 1
                 [] byte = "b" -> 2
                 [] byte = "c" -> 3
                 [] OTHER      -> 0

\* 遷移関数 (状態 x クラス -> 状態)。0 は dead。
Delta == [ s \in 0..4, c \in 0..3 |->
             CASE s = 1 /\ c = 1 -> 2   \* start --'a'--> accept("a")
               [] s = 2 /\ c = 2 -> 3   \* "a"   --'b'--> "ab" (非受理)
               [] s = 3 /\ c = 3 -> 4   \* "ab"  --'c'--> accept("abc")
               [] OTHER           -> 0 ] \* それ以外は全て dead

MaxLen == 4   \* 検査する入力の最大バイト長

(* ---- 宣言的な参照仕様 (ground truth): 最長受理接頭辞 ---- *)

RECURSIVE StatesAfter(_, _)
\* seq を s から順に遷移して通過する状態列 (seq は全て live 遷移である前提)
StatesAfter(s, seq) ==
    IF seq = << >> THEN << >>
    ELSE LET ns == Delta[s, Class(Head(seq))]
         IN <<ns>> \o StatesAfter(ns, Tail(seq))

MaxOf(S) == CHOOSE x \in S : \A y \in S : y <= x

\* seq を消費したときの最長受理接頭辞の長さ (受理が無ければ -1 = None)
MaxAcceptPrefix(seq) ==
    LET traj == StatesAfter(StartState, seq)
        base == IF Accepting(StartState) THEN {0} ELSE {}
        accs == base \cup { i \in 1..Len(traj) : Accepting(traj[i]) }
    IN IF accs = {} THEN -1 ELSE MaxOf(accs)

\* seq を消費した後の DFA 状態
StateAfterSeq(seq) ==
    IF seq = << >> THEN StartState
    ELSE LET t == StatesAfter(StartState, seq) IN t[Len(t)]

(* ---- 実装の逐次ループのモデル ---- *)

VARIABLES
    consumed,   \* これまで live 遷移した入力バイト列
    state,      \* 現在の DFA 状態
    lastAcc,    \* last_accept のマッチ長 (無ければ -1)
    dead        \* dead 状態に落ちて打ち切ったか

vars == <<consumed, state, lastAcc, dead>>

Init ==
    /\ consumed = << >>
    /\ state = StartState
    /\ lastAcc = (IF Accepting(StartState) THEN 0 ELSE -1)  \* 長さ0マッチの検査
    /\ dead = FALSE

\* 1 バイト消費 (実装 DfaTable::run のループ本体)
Consume(b) ==
    /\ ~dead
    /\ Len(consumed) < MaxLen
    /\ LET ns == Delta[state, Class(b)]
       IN IF ns = DeadState \/ ns >= StateCount
          THEN /\ dead' = TRUE            \* dead で break, last_accept は不変
               /\ UNCHANGED <<consumed, state, lastAcc>>
          ELSE /\ consumed' = Append(consumed, b)
               /\ state' = ns
               /\ lastAcc' = IF Accepting(ns) THEN Len(consumed) + 1 ELSE lastAcc
               /\ dead' = FALSE

Done == (dead \/ Len(consumed) >= MaxLen) /\ UNCHANGED vars

Next == (\E b \in Alphabet : Consume(b)) \/ Done

Spec == Init /\ [][Next]_vars

(*---------------------------- 検証したい不変条件 --------------------------*)

TypeOK ==
    /\ consumed \in Seq(Alphabet)
    /\ state \in 0..(StateCount - 1)
    /\ lastAcc \in (-1)..MaxLen
    /\ dead \in BOOLEAN

\* [核心1 決定性] 逐次追跡した現状態は、宣言的に畳み込んだ状態と常に一致。
StateCorrect == ~dead => (state = StateAfterSeq(consumed))

\* [核心2 最長一致] 逐次追跡した last_accept は、宣言的な最長受理接頭辞と常に一致。
\* すなわち DFA_RUN は「受理する最長の接頭辞」を返す (maximal munch)。
LongestMatch == lastAcc = MaxAcceptPrefix(consumed)

Correctness ==
    /\ TypeOK
    /\ StateCorrect
    /\ LongestMatch
=============================================================================
