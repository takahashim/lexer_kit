# frozen_string_literal: true

# 字句解析の意味（docs/semantics.ja.md の第1部）を、fmspec で書いた形式的な仕様。
#
# 定義（パターン、規則、モード、keyword）は定数の表で与える。
# 表は formal/fmspec/definitions.rb で作り、Model#with で定義ごとに差し替える。
# 入力は、load で読み込む。候補は、定義が使うバイトの上の長さ N（definitions.rb）以下のすべての列である。
# 実装との照合（formal/fmspec/conformance.rb）では、load と finish の後の result を、実装の結果と比べる。
# 各節との対応は、コメントの「§」で示す。
#
# 名前の番号と「なし」を表す値は、definitions.rb の定数と同じである。
# 規則は 0 から 7、keyword は 8 から 10、delimited のテキストは 11 + モードの番号、INVALID は 15。
# push の 4 は push なし、scan と find の N + 1 は「見つからない」、unclosed の 8 は「なし」。
require "fmspec"

# fmspec の式は Ruby のメソッドを呼べないので、between? に書き換えない。
# rubocop:disable Style/ComparableBetween
require_relative "definitions"

LexingSpec = Fmspec.define(:lexing) do
  default = LexingDefinitions.tables(:keywords)
  # 入力の長さの上限 n と、find と scan が「見つからない」ときに返す n + 1。型と、量化の範囲と、減少量に使う。
  n = LexingDefinitions::N
  last = n - 1
  not_found = n + 1
  # stack の長さの上限。default に加えて、1バイト以上進む1歩ごとに高々1つ積む。
  stack_max = n + 1
  # candidate と chosen は n と not_found を数で書くので、N を変えたらそちらも直す。
  raise "N を変えたら、candidate と chosen の 4 と 5 を直す" unless n == 4

  # §2 パターン：ε、バイトの範囲、連接、選択、繰り返し。子の節点の番号は親より小さい。
  kind = enum(:kind, :eps, :set, :cat, :alt, :star)
  pattern = record(kind: kind, lo: int(0..255), hi: int(0..255), a: int(0..15), b: int(0..15))
  # §3.1 規則。scan が偽なら token の規則、真なら scan_until の規則。
  # 区切りとエスケープは、pool の中の位置 off と長さ len で表す。エスケープの長さ 0 は、エスケープなし。
  rule = record(mode: int(0..3), scan: bool, root: int(0..15), skip: bool, kw: bool, push: int(0..4), pop: bool,
                o_off: int(0..15), o_len: int(0..4), c_off: int(0..15), c_len: int(0..4),
                e_off: int(0..15), e_len: int(0..4), e_starts: bool, e_ends: bool)
  # §3.1 モード。delim が真なら delimited のモードで、偽なら通常のモード（ほかのフィールドは使わない）。
  mode = record(delim: bool, d_off: int(0..15), d_len: int(0..4), e_off: int(0..15), e_len: int(0..4),
                e_starts: bool, e_ends: bool, skip: bool, inner: int(0..3))
  # §3.1 keyword の表の項目。
  keyword = record(mode: int(0..3), off: int(0..15), len: int(0..4))
  bytes = list_of(int(0..255), max: n)
  # トークン：名前の番号、開始の位置、長さ。
  token = tuple(int(0..15), int(0..n), int(0..n))

  constant :re, list_of(pattern, max: 16), default[:re]
  constant :rules, list_of(rule, max: 8), default[:rules]
  constant :modes, list_of(mode, max: 4), default[:modes]
  constant :kws, list_of(keyword, max: 3), default[:kws]
  constant :pool, list_of(int(0..255), max: 16), default[:pool]
  constant :inputs, list_of(bytes, max: 800), LexingDefinitions.inputs(:keywords)
  # 入力の例と、lex の結果（トークンの列、終わったときの stack、閉じていない scan_until）。
  example = record(inp: bytes, out: list_of(token, max: n), stack: list_of(int(0..3), max: stack_max), unclosed: int(0..8))
  constant :examples, list_of(example, max: 8), default[:examples]

  # §2 input[i, j) が、表の r 番目の節点の言語に属する。j <= |input| で呼ぶ。
  define(:matches, inp: bytes, r: int(0..15), i: int(0..n), j: int(0..n), returns: bool) do |inp, r, i, j|
    decreases((r * not_found) + (j - i)) do
      ite(const(:re)[r][:kind] == :eps, i == j,
          ite(const(:re)[r][:kind] == :set,
              j == i + 1 && const(:re)[r][:lo] <= inp[i] && inp[i] <= const(:re)[r][:hi],
              ite(const(:re)[r][:kind] == :cat,
                  exists(int(0..n)) { |k| i <= k && k <= j && matches(inp, const(:re)[r][:a], i, k) && matches(inp, const(:re)[r][:b], k, j) },
                  ite(const(:re)[r][:kind] == :alt,
                      matches(inp, const(:re)[r][:a], i, j) || matches(inp, const(:re)[r][:b], i, j),
                      i == j || exists(int(0..n)) { |k| i < k && k <= j && matches(inp, const(:re)[r][:a], i, k) && matches(inp, r, k, j) }))))
    end
  end

  # input[pos, pos+len) が、pool[off, off+len) に等しい。
  define(:eq_at, inp: bytes, pos: int(-n..n), off: int(0..15), len: int(0..n), returns: bool) do |inp, pos, off, len|
    pos >= 0 && pos + len <= inp.size &&
      forall(int(0..last)) { |k| implies(k < len, inp[pos + k] == const(:pool)[off + k]) }
  end

  # h >= p で、input[h, h+|c|) = c である最小の h。なければ not_found。
  define(:find, inp: bytes, c_off: int(0..15), c_len: int(1..n), p: int(0..n), returns: int(0..not_found)) do |inp, c_off, c_len, p|
    decreases(not_found - p) do
      ite(p + c_len > inp.size, not_found,
          ite(eq_at(inp, p, c_off, c_len), p, find(inp, c_off, c_len, p + 1)))
    end
  end

  # §4.4 scan(c, e, s, p)。見つかった位置 h か、not_found。
  # 区切りで始まるエスケープの条件を、区切りで終わるエスケープの条件より先に調べる。
  define(:scan, inp: bytes, c_off: int(0..15), c_len: int(1..n), e_off: int(0..15), e_len: int(0..n),
                e_starts: bool, e_ends: bool, s: int(0..n), p: int(0..n), returns: int(0..not_found)) do |inp, c_off, c_len, e_off, e_len, e_starts, e_ends, s, p|
    decreases(not_found - p) do
      ite(find(inp, c_off, c_len, p) == not_found, not_found,
          ite(e_starts && eq_at(inp, find(inp, c_off, c_len, p), e_off, e_len),
              scan(inp, c_off, c_len, e_off, e_len, e_starts, e_ends, s, find(inp, c_off, c_len, p) + e_len),
              ite(e_ends && find(inp, c_off, c_len, p) - (e_len - c_len) >= s &&
                    eq_at(inp, find(inp, c_off, c_len, p) - (e_len - c_len), e_off, e_len),
                  scan(inp, c_off, c_len, e_off, e_len, e_starts, e_ends, s, find(inp, c_off, c_len, p) + c_len),
                  find(inp, c_off, c_len, p))))
    end
  end

  # §4.1 scan_until の規則 i で、開き区切りの後から閉じ区切りを探した結果。開き区切りが pos で一致するときに呼ぶ。
  define(:close_at, inp: bytes, i: int(0..7), pos: int(0..n), returns: int(0..not_found)) do |inp, i, pos|
    scan(inp, const(:rules)[i][:c_off], const(:rules)[i][:c_len], const(:rules)[i][:e_off], const(:rules)[i][:e_len],
         const(:rules)[i][:e_starts], const(:rules)[i][:e_ends], pos + const(:rules)[i][:o_len], pos + const(:rules)[i][:o_len])
  end

  # §4.1 規則 i が、モード m の位置 pos で、長さ l（1以上）の候補である。
  # candidate と chosen は展開する定義で、構築時の値を読めないので、n と not_found を数（4 と 5）で書く。
  # 型を書いた定義にすれば名前で書けるが、展開しなくなる分、検査が2割ほど遅くなった。
  # scan_until の規則の長さは end − pos で、end は閉じ区切りの後か、見つからなければ n。
  define(:candidate) do |inp, m, pos, i, l|
    i < const(:rules).size && const(:rules)[i][:mode] == m && l >= 1 && pos + l <= inp.size &&
      ite(const(:rules)[i][:scan],
          eq_at(inp, pos, const(:rules)[i][:o_off], const(:rules)[i][:o_len]) &&
            ite(close_at(inp, i, pos) == 5, pos + l == inp.size, close_at(inp, i, pos) + const(:rules)[i][:c_len] == pos + l),
          matches(inp, const(:rules)[i][:root], pos, pos + l))
  end

  # §4.1 候補 (i, l) が選ばれる。l が最大で、l が最大の組が複数あれば i が最小。
  define(:chosen) do |inp, m, pos, i, l|
    candidate(inp, m, pos, i, l) &&
      forall(int(0..7)) { |j| forall(int(1..4)) { |q| implies(q > l || (q == l && j < i), !candidate(inp, m, pos, j, q)) } }
  end

  # §4.3 モード m の keyword の表で、input[pos, pos+l) に等しい項目の番号。k 番目から探し、なければ 3。
  define(:kw_find, inp: bytes, m: int(0..3), pos: int(0..n), l: int(1..n), k: int(0..3), returns: int(0..3)) do |inp, m, pos, l, k|
    decreases(3 - k) do
      ite(k >= const(:kws).size, 3,
          ite(const(:kws)[k][:mode] == m && const(:kws)[k][:len] == l && eq_at(inp, pos, const(:kws)[k][:off], l),
              k, kw_find(inp, m, pos, l, k + 1)))
    end
  end

  # §4.3 kw(r_i, w) の名前の番号。
  define(:kw_name) do |inp, m, pos, i, l|
    ite(const(:rules)[i][:kw] && kw_find(inp, m, pos, l, 0) != 3, 8 + kw_find(inp, m, pos, l, 0), i)
  end

  # §4 状態：位置 pos と stack。結果として、出したトークンの列と、閉じていない scan_until を持つ。
  state :loaded, bool, initial: false
  state :inp, bytes, initial: []
  state :pos, int(0..n), initial: 0
  state :stack, list_of(int(0..3), max: stack_max), initial: [0]
  state :out, list_of(token, max: n), initial: []
  state :unclosed, int(0..8), initial: 8
  # 字句解析が終わったか（§5）と、そのときのトークンの列。
  state :done, bool, initial: false
  state :result, list_of(token, max: n), initial: []
  state :result_stack, list_of(int(0..3), max: stack_max), initial: [0]
  state :result_unclosed, int(0..8), initial: 8

  # §1 入力を読み込む。w は、入力の候補 inputs の番号である。
  # 引数を domain { |s| s.inputs } にすると、fmspec の検査が状態を調べる前に止まらなくなるので、番号で渡す。
  action :load, w: int(0..799) do |s, w|
    guard { !s.loaded && w < s.inputs.size }
    update(:loaded) { true }
    update(:inp) { s.inputs[w] }
  end

  # §5 pos = n になったら、結果を確定する。
  action :finish do |s|
    guard { s.loaded && !s.done && s.pos == s.inp.size }
    update(:done) { true }
    update(:result) { s.out }
    update(:result_stack) { s.stack }
    update(:result_unclosed) { s.unclosed }
  end

  # §4.1 通常のモードで、選ばれた候補 (i, l) で進む1歩。
  action :step, i: int(0..7), l: int(1..n) do |s, i, l|
    guard { s.loaded && s.pos < s.inp.size && !const(:modes)[s.stack.last][:delim] && chosen(s.inp, s.stack.last, s.pos, i, l) }
    update(:pos) { s.pos + l }
    update(:out) { ite(const(:rules)[i][:skip], s.out, s.out.push([kw_name(s.inp, s.stack.last, s.pos, i, l), s.pos, l])) }
    update(:stack) do
      ite(const(:rules)[i][:push] != 4, s.stack.push(const(:rules)[i][:push]),
          ite(const(:rules)[i][:pop] && s.stack.size >= 2, s.stack.pop, s.stack))
    end
    update(:unclosed) { ite(const(:rules)[i][:scan] && close_at(s.inp, i, s.pos) == not_found, i, 8) }
  end

  # §4.1 候補がなければ、INVALID のトークンを1バイトで出す。
  action :invalid do |s|
    guard do
      s.loaded && s.pos < s.inp.size && !const(:modes)[s.stack.last][:delim] &&
        forall(int(0..7)) { |j| forall(int(1..n)) { |q| !candidate(s.inp, s.stack.last, s.pos, j, q) } }
    end
    update(:pos) { s.pos + 1 }
    update(:out) { s.out.push([15, s.pos, 1]) }
    update(:unclosed) { 8 }
  end

  # §4.2 delimited のモードの1歩。
  action :delimited do |s|
    guard { s.loaded && s.pos < s.inp.size && const(:modes)[s.stack.last][:delim] }
    m = let { s.stack.last }
    h = let do
      scan(s.inp, const(:modes)[m][:d_off], const(:modes)[m][:d_len], const(:modes)[m][:e_off], const(:modes)[m][:e_len],
           const(:modes)[m][:e_starts], const(:modes)[m][:e_ends], s.pos, s.pos)
    end
    stop = let { min(h, s.inp.size) }
    update(:pos) { ite(h == not_found, s.inp.size, h + const(:modes)[m][:d_len]) }
    update(:out) { ite(stop > s.pos && !const(:modes)[m][:skip], s.out.push([11 + m, s.pos, stop - s.pos]), s.out) }
    update(:stack) { ite(h == not_found, s.stack, s.stack.push(const(:modes)[m][:inner])) }
    update(:unclosed) { 8 }
  end

  # §5 字句解析は、pos = n で終わる。
  terminal { |s| s.done } # rubocop:disable Style/SymbolProc -- fmspec の宣言はブロックで書く

  # §5 決定性：選ばれる候補は高々1つである。
  invariant(:deterministic) do |s|
    implies(s.pos < s.inp.size && !const(:modes)[s.stack.last][:delim],
            forall(int(0..7)) do |i1|
              forall(int(1..n)) do |l1|
                forall(int(0..7)) do |i2|
                  forall(int(1..n)) do |l2|
                    implies(chosen(s.inp, s.stack.last, s.pos, i1, l1) && chosen(s.inp, s.stack.last, s.pos, i2, l2),
                            i1 == i2 && l1 == l2)
                  end
                end
              end
            end)
  end

  # §5 全域性：トークンは1バイト以上で、位置の順に並び、重ならず、pos より手前にある。
  invariant(:tokens_ordered) do |s|
    forall(int(0..last)) do |k|
      implies(k < s.out.size,
              s.out[k][2] >= 1 && s.out[k][1] + s.out[k][2] <= s.pos &&
                implies(k + 1 < s.out.size, s.out[k][1] + s.out[k][2] <= s.out[k + 1][1]))
    end
  end

  # §4.1 skip の規則の名前のトークンは出ない。
  invariant(:skip_not_emitted) do |s|
    forall(int(0..last)) { |k| implies(k < s.out.size && s.out[k][0] < 8, !const(:rules)[s.out[k][0]][:skip]) }
  end

  # §4 stack の先頭は default のままで、空にならない。
  invariant(:default_at_bottom) { |s| s.stack.size >= 1 && s.stack[0] == 0 }

  # §5 閉じていない scan_until は、入力の終わりでだけ起きる。
  invariant(:unclosed_at_end) { |s| implies(s.unclosed != 8, s.pos == s.inp.size) }

  # 例の入力の lex の結果は、例に書いたとおりである。
  invariant(:examples) do |s|
    forall(int(0..7)) do |k|
      implies(s.done && k < s.examples.size && s.inp == s.examples[k][:inp],
              s.out == s.examples[k][:out] && s.stack == s.examples[k][:stack] && s.unclosed == s.examples[k][:unclosed])
    end
  end
end
# rubocop:enable Style/ComparableBetween
