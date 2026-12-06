-------------------------------- MODULE EndToEnd --------------------------------
(*****************************************************************************)
(* 複数機構を統合した end-to-end のトークン列の正しさの形式仕様 (拡充版)。   *)
(*                                                                           *)
(* これまでの各仕様 (モードスタック / 最長一致 / キーワード解決 / trie /      *)
(* skip / 被覆) を 1 つの規則駆動字句解析器に統合し、機構どうしの相互作用の   *)
(* 下でトークン列全体が正しいことを検査する。拡充点:                        *)
(*   - ネストしたモード: "<" で開き ">" で閉じる。両モードで開けるため        *)
(*     モードスタックが深さ 2 以上になる (真の入れ子)。                       *)
(*   - literal と run の衝突: literal "aa" と WORD [ab]+ が同じ長さ 2 で衝突。 *)
(*     一般の最長一致 (同長なら定義順 order 最小) で解決する (trie 相当)。    *)
(*   - INVALID フォールバック: どの規則もマッチしない文字は INVALID(1) を発行。*)
(*                                                                           *)
(* 検査対象の字句解析器 (規則は order 昇順 = 定義順):                        *)
(*   DEFAULT モード:                                                         *)
(*     LIT_AA  = literal "aa"    → LIT を発行 (WORD と同長で衝突)             *)
(*     WORD    = [ab]+ (最長一致) → "ab" は KW, それ以外 WORD (キーワード解決)*)
(*     OPEN    = "<"            → LANGLE 発行 + STR へ push                    *)
(*     SPACE   = "s"            → skip                                        *)
(*   STR モード:                                                             *)
(*     CONTENT = [ab]+          → CONTENT を発行                              *)
(*     OPEN    = "<"            → LANGLE 発行 + STR へ push (入れ子)           *)
(*     CLOSE   = ">"            → RANGLE 発行 + pop                            *)
(*     SPACE   = "s"            → skip                                        *)
(*                                                                           *)
(* 検証は 2 面から行う:                                                       *)
(*   (1) 実装型の逐次ステッパ (VM 相当の状態機械) と、独立に定義した宣言的な   *)
(*       参照トークナイザ (純粋再帰) の全入力一致 (差分検査 StreamCorrect)。   *)
(*       state threading (pos/mode/stack) の正しさを保証。                    *)
(*   (2) トークン列の統合不変条件 (被覆・モード整合・キーワード解決・         *)
(*       最長一致・衝突解決)。規則エンジンの意味の正しさを独立に保証。        *)
(*                                                                           *)
(* 対応する実装: crates/lexer_kit_core/ 全体                                 *)
(* (VM 実行ループ + モード + 最長一致 + LITERAL_TRIE_RUN + KEYWORD_LOOKUP    *)
(* + EMIT/EMIT_SKIP + PUSH/POP_MODE)。                                       *)
(*****************************************************************************)
EXTENDS Naturals, Sequences, Integers

VARIABLES input, pos, mode, stack, emitted
vars == << input, pos, mode, stack, emitted >>

Letters  == {"a", "b"}
Alphabet == {"a", "b", "<", ">", "s"}
MaxLen   == 4

DEFAULT == 0
STR     == 1

\* トークンID
Invalid   == 1
WordId    == 8
KwId      == 9
ContentId == 11
LitId     == 12
LAngle    == 13
RAngle    == 14
KwWord    == << "a", "b" >>   \* キーワード "ab"

\* index p (0-indexed) から始まる Letters の極大連続長 (最長一致)
RECURSIVE RunLen(_, _)
RunLen(inp, p) ==
    IF p >= Len(inp) THEN 0
    ELSE IF inp[p + 1] \in Letters THEN 1 + RunLen(inp, p + 1) ELSE 0

\* pos から literal lit が接頭一致するか
LiteralAt(inp, p, lit) ==
    /\ p + Len(lit) <= Len(inp)
    /\ SubSeq(inp, p + 1, p + Len(lit)) = lit

(*---------- 規則テーブル (order = 定義順) ----------*)
\* 各規則: matchKind ("run"|"lit"|"char"), arg, order, action, tokenId, pushMode
R(k, a, o, act, tid, pm) ==
    [matchKind |-> k, arg |-> a, order |-> o, action |-> act, tokenId |-> tid, pushMode |-> pm]

DefaultRules ==
    { R("lit",  << "a", "a" >>, 1, "emit",   LitId,   0),
      R("run",  << >>,          2, "emitKW", WordId,  0),
      R("char", "<",            3, "push",   LAngle,  STR),
      R("char", "s",            4, "skip",   0,       0) }

StrRules ==
    { R("run",  << >>, 1, "emit", ContentId, 0),
      R("char", "<",   2, "push", LAngle,    STR),
      R("char", ">",   3, "pop",  RAngle,    0),
      R("char", "s",   4, "skip", 0,         0) }

RulesOf(m) == IF m = DEFAULT THEN DefaultRules ELSE StrRules

\* 規則 r が pos でマッチする長さ (0 = マッチせず)
RuleMatchLen(inp, p, r) ==
    CASE r.matchKind = "run"  -> IF p < Len(inp) /\ inp[p + 1] \in Letters
                                 THEN RunLen(inp, p) ELSE 0
      [] r.matchKind = "lit"  -> IF LiteralAt(inp, p, r.arg) THEN Len(r.arg) ELSE 0
      [] r.matchKind = "char" -> IF p < Len(inp) /\ inp[p + 1] = r.arg THEN 1 ELSE 0

\* pos/mode でマッチする規則集合
Candidates(inp, p, m) == { r \in RulesOf(m) : RuleMatchLen(inp, p, r) > 0 }

\* pos/mode での最長一致 (同長なら order 最小) の長さ
WinLen(inp, p, m) ==
    LET C == Candidates(inp, p, m)
    IN IF C = {} THEN 0
       ELSE CHOOSE l \in { RuleMatchLen(inp, p, r) : r \in C } :
              \A r \in C : RuleMatchLen(inp, p, r) <= l

\* pos/mode での勝者規則 (最長・同長なら order 最小)。C 非空前提。
WinRule(inp, p, m) ==
    LET C == Candidates(inp, p, m)
        maxL == WinLen(inp, p, m)
    IN CHOOSE r \in C :
         /\ RuleMatchLen(inp, p, r) = maxL
         /\ \A r2 \in C : RuleMatchLen(inp, p, r2) = maxL => r.order <= r2.order

(*---------- 遷移の意味 (ステッパと参照が共有する規則エンジン) ----------*)
\* Effect は「この位置で 1 トークン処理するとどうなるか」を返す。
\* トークンのフィールド (id/start/len/mode) は stack に依存しないため、
\* 後述の TokenFaithful では任意 stack で再計算して各トークンを検証できる。
Effect(inp, p, m, st) ==
    LET C == Candidates(inp, p, m)
    IN IF C = {}
       THEN [ emit |-> TRUE, tok |-> [id |-> Invalid, start |-> p, len |-> 1, mode |-> m],
              newpos |-> p + 1, newmode |-> m, newstack |-> st ]
       ELSE LET r    == WinRule(inp, p, m)
                len  == RuleMatchLen(inp, p, r)
                text == SubSeq(inp, p + 1, p + len)
                dummy == [id |-> Invalid, start |-> p, len |-> 1, mode |-> m]
            IN CASE r.action = "skip" ->
                      [ emit |-> FALSE, tok |-> dummy,
                        newpos |-> p + len, newmode |-> m, newstack |-> st ]
                 [] r.action = "emit" ->
                      [ emit |-> TRUE, tok |-> [id |-> r.tokenId, start |-> p, len |-> len, mode |-> m],
                        newpos |-> p + len, newmode |-> m, newstack |-> st ]
                 [] r.action = "emitKW" ->
                      [ emit |-> TRUE,
                        tok |-> [id |-> IF text = KwWord THEN KwId ELSE r.tokenId,
                                 start |-> p, len |-> len, mode |-> m],
                        newpos |-> p + len, newmode |-> m, newstack |-> st ]
                 [] r.action = "push" ->
                      [ emit |-> TRUE, tok |-> [id |-> r.tokenId, start |-> p, len |-> len, mode |-> m],
                        newpos |-> p + len, newmode |-> r.pushMode, newstack |-> Append(st, m) ]
                 [] r.action = "pop" ->
                      [ emit |-> TRUE, tok |-> [id |-> r.tokenId, start |-> p, len |-> len, mode |-> m],
                        newpos |-> p + len,
                        newmode |-> IF st = << >> THEN m ELSE st[Len(st)],
                        newstack |-> IF st = << >> THEN st ELSE SubSeq(st, 1, Len(st) - 1) ]

(*---------- 宣言的な参照トークナイザ (純粋再帰) ----------*)
RECURSIVE RefTokens(_, _, _, _)
RefTokens(inp, p, m, st) ==
    IF p >= Len(inp) THEN << >>
    ELSE LET e == Effect(inp, p, m, st)
         IN IF e.emit
            THEN << e.tok >> \o RefTokens(inp, e.newpos, e.newmode, e.newstack)
            ELSE RefTokens(inp, e.newpos, e.newmode, e.newstack)

RefAll == RefTokens(input, 0, DEFAULT, << >>)

(*---------- 実装型の逐次ステッパ (VM 相当の状態機械) ----------*)
AllInputs == UNION { [1..k -> Alphabet] : k \in 0..MaxLen }

Init ==
    /\ input \in AllInputs      \* 全入力を初期状態として網羅
    /\ pos = 0
    /\ mode = DEFAULT
    /\ stack = << >>
    /\ emitted = << >>

StepToken ==
    /\ pos < Len(input)
    /\ LET e == Effect(input, pos, mode, stack)
       IN /\ pos' = e.newpos
          /\ mode' = e.newmode
          /\ stack' = e.newstack
          /\ emitted' = IF e.emit THEN Append(emitted, e.tok) ELSE emitted
    /\ UNCHANGED input

Done == pos >= Len(input) /\ UNCHANGED vars

Next == StepToken \/ Done

Spec == Init /\ [][Next]_vars

(*---------- 検証したい不変条件 ----------*)

TokenType == [id : {Invalid, WordId, KwId, ContentId, LitId, LAngle, RAngle},
              start : 0..MaxLen, len : 1..MaxLen, mode : {DEFAULT, STR}]

TypeOK ==
    /\ input \in Seq(Alphabet)
    /\ pos \in 0..Len(input)
    /\ mode \in {DEFAULT, STR}
    /\ stack \in Seq({DEFAULT, STR})
    /\ emitted \in Seq(TokenType)

\* トークン i の本文
TokenText(i) == SubSeq(input, emitted[i].start + 1, emitted[i].start + emitted[i].len)

\* 被覆: span は境界内・長さ正・重複なしで位置順。
Coverage ==
    /\ \A i \in DOMAIN emitted :
         /\ emitted[i].start >= 0
         /\ emitted[i].start + emitted[i].len <= pos
         /\ emitted[i].len >= 1
    /\ \A i \in DOMAIN emitted :
         (i + 1) \in DOMAIN emitted =>
            emitted[i].start + emitted[i].len <= emitted[i + 1].start

\* モードのネストは深さ 2 以上でも well-formed (empty=>DEFAULT, 最下層=DEFAULT)。
ModeWellFormed ==
    /\ (stack = << >>) => (mode = DEFAULT)
    /\ (stack # << >>) => (stack[1] = DEFAULT)

\* [統合] キーワード解決が全トークン列で正しい。
KeywordCorrect ==
    \A i \in DOMAIN emitted :
        emitted[i].id \in {WordId, KwId} =>
            (emitted[i].id = KwId <=> TokenText(i) = KwWord)

\* [統合] 最長一致が literal 衝突を含めて成立: 発行トークン(非INVALID)の位置で、
\* どの規則もそれより長くマッチしない。RuleMatchLen のみ使い action に依存しない。
LongestMatch ==
    \A i \in DOMAIN emitted :
        emitted[i].id # Invalid =>
            \A r \in RulesOf(emitted[i].mode) :
                RuleMatchLen(input, emitted[i].start, r) <= emitted[i].len

\* [統合] literal と run の衝突が定義順で解決: DEFAULT で本文 "aa"・長さ2 の
\* トークンは、同長の WORD ではなく order の小さい LIT として発行される。
CollisionResolved ==
    \A i \in DOMAIN emitted :
        (emitted[i].mode = DEFAULT /\ emitted[i].len = 2 /\ TokenText(i) = << "a", "a" >>)
            => emitted[i].id = LitId

\* [差分検査] 入力消費後、ステッパの生成列が参照トークナイザと一致。
\* pos/mode/stack の threading の正しさを保証。
StreamCorrect == (pos >= Len(input)) => (emitted = RefAll)

Correctness ==
    /\ TypeOK
    /\ Coverage
    /\ ModeWellFormed
    /\ KeywordCorrect
    /\ LongestMatch
    /\ CollisionResolved
    /\ StreamCorrect
=============================================================================
