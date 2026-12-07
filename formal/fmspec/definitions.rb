# frozen_string_literal: true

# formal/fmspec/lexing.rb に渡す、字句解析の定義の表。
#
# 定義は、パターンの木を Ruby の配列で書き、tables で fmspec の定数の表に平らにする。
# 名前の番号は、規則が 0 から 7、keyword が 8 から 10、delimited のテキストが 11 + モードの番号、INVALID が 15 である。
module LexingDefinitions
  N = 4 # 入力の長さの上限
  NO_PUSH = 4
  NO_RULE = 8 # 閉じていない scan_until が「なし」
  NOT_FOUND = 5 # scan と find の「見つからない」
  INVALID = 15

  # パターンの木。
  module P
    module_function

    def byte(char) = [:set, char.ord, char.ord]
    def range(first, last) = [:set, first.ord, last.ord]
    def cat(left, right) = [:cat, left, right]
    def alt(left, right) = [:alt, left, right]
    def star(a) = [:star, a]
    def plus(a) = cat(a, star(a))
    def str(text) = text.chars.map { |c| byte(c) }.reduce { |a, b| cat(a, b) }
  end

  # 規則の値の既定。
  RULE = { scan: false, skip: false, kw: false, push: nil, pop: false, open: nil, close: nil, escape: nil }.freeze

  # 定義：alphabet（入力に使うバイト）、modes（モードの列。0 が default）。
  # 通常のモードは rules と keywords を、delimited のモードは delim、escape、skip、inner を持つ。
  DEFINITIONS = {
    # 最長一致、先に並ぶ規則、skip、keyword、INVALID。
    keywords: {
      alphabet: "ab\" {",
      modes: [
        { rules: [
            { pattern: P.plus(P.range("a", "b")), kw: true },
            { pattern: P.str("\"\"") },
            { pattern: P.alt(P.str("\""), P.str("\"\"")) },
            { pattern: P.byte(" "), skip: true }
          ],
          keywords: %w[ab b] }
      ],
      examples: [
        { input: "ab b", tokens: [[8, 0, 2], [9, 3, 1]] }, # keyword の ab と b。空白は skip
        { input: "aba", tokens: [[0, 0, 3]] }, # 最長一致。aba は keyword でない
        { input: "\"\"\"", tokens: [[1, 0, 2], [2, 2, 1]] }, # "" は規則 1 と 2 が長さ2で並び、先の 1
        { input: "{a", tokens: [[15, 0, 1], [0, 1, 1]] }     # INVALID の1バイト
      ]
    },
    # push と pop、scan_until（エスケープは区切りで始まるものと終わるもの）、keyword はそのモードにだけ効く。
    modes_and_scan_until: {
      alphabet: "ab\"\\{}",
      modes: [
        { rules: [
            { pattern: P.plus(P.range("a", "b")), kw: true },
            { pattern: P.byte("{"), push: 1 },
            { scan: true, open: "\"", close: "\"", escape: "\\\"" },
            { scan: true, open: "a", close: "b", escape: "bb" },
            { pattern: P.byte("}"), pop: true }
          ],
          keywords: [] },
        { rules: [
            { pattern: P.plus(P.range("a", "b")), kw: true },
            { pattern: P.byte("}"), pop: true },
            { pattern: P.byte("{"), push: 1 }
          ],
          keywords: %w[ab] }
      ],
      examples: [
        { input: "b{ab", tokens: [[0, 0, 1], [1, 1, 1], [8, 2, 2]], stack: [0, 1] }, # keyword はモード1でだけ効く
        { input: "\"\\\"\"", tokens: [[2, 0, 4]] }, # "\"" の \" は区切りにならない
        { input: "\"\\\"", tokens: [[2, 0, 3]], unclosed: 2 }, # "\" は閉じていない
        { input: "a\"b", tokens: [[3, 0, 3]] }, # scan_until もトークン全体の長さで競う
        { input: "abb", tokens: [[0, 0, 3]] },                         # 長さ3で並び、先の規則 0
        { input: "a\"bb", tokens: [[3, 0, 4]], unclosed: 3 },          # bb は区切りにならない
        { input: "}}", tokens: [[4, 0, 1], [4, 1, 1]] },               # 要素が1つの stack の pop は何もしない
        { input: "{}}", tokens: [[1, 0, 1], [6, 1, 1], [4, 2, 1]] }
      ]
    },
    # push で入る delimited のモード。エスケープは区切りで終わる。
    delimited_pushed: {
      alphabet: "a\"\\{}",
      modes: [
        { rules: [
            { pattern: P.byte("\""), push: 1 },
            { pattern: P.plus(P.byte("a")) }
          ],
          keywords: [] },
        { delim: "{", escape: "\\{", skip: false, inner: 2 },
        { rules: [
            { pattern: P.plus(P.byte("a")) },
            { pattern: P.byte("}"), pop: true }
          ],
          keywords: [] }
      ],
      examples: [
        { input: "\"a{a", tokens: [[0, 0, 1], [12, 1, 1], [2, 3, 1]], stack: [0, 1, 2] },
        { input: "\"\\{a", tokens: [[0, 0, 1], [12, 1, 3]], stack: [0, 1] }, # \{ は区切りにならない
        { input: "\"{}a", tokens: [[0, 0, 1], [3, 2, 1], [12, 3, 1]], stack: [0, 1] } # 空のテキストは出さない
      ]
    },
    # default が delimited のモード。エスケープは区切りで始まり、区切りで終わる。
    delimited_default: {
      alphabet: "a{} ",
      modes: [
        { delim: "{", escape: "{{", skip: false, inner: 1 },
        { rules: [
            { pattern: P.plus(P.byte("a")) },
            { pattern: P.byte("}"), pop: true },
            { pattern: P.byte(" "), skip: true }
          ],
          keywords: [] }
      ],
      examples: [
        { input: "a{{a", tokens: [[11, 0, 4]] }, # {{ は区切りにならない
        { input: "{a}a", tokens: [[0, 1, 1], [1, 2, 1], [11, 3, 1]] },
        { input: "a{ }", tokens: [[11, 0, 1], [1, 3, 1]] },
        { input: "{{{a", tokens: [[11, 0, 4]] } # 3つ目の { は、2つ目と組む {{ で終わるので区切りにならない
      ]
    },
    # skip の delimited のモード。
    delimited_skip: {
      alphabet: "a{}",
      modes: [
        { delim: "{", escape: "{{", skip: true, inner: 1 },
        { rules: [
            { pattern: P.plus(P.byte("a")) },
            { pattern: P.byte("}"), pop: true }
          ],
          keywords: [] }
      ],
      examples: [
        { input: "a{a}", tokens: [[0, 2, 1], [1, 3, 1]] }
      ]
    }
  }.freeze

  # すべての定義の alphabet を合わせたもの。入力の候補は、この上の長さ N 以下の列である。
  ALPHABET = DEFINITIONS.values.flat_map { |d| d[:alphabet].bytes }.uniq.sort.freeze

  module_function

  # 長さ N 以下の、ALPHABET の上のすべての列。
  def inputs
    (0..N).flat_map { |len| ALPHABET.repeated_permutation(len).to_a }
  end

  # 定義を、lexing.rb の定数の表にする。
  def tables(name)
    Flattener.new.run(DEFINITIONS.fetch(name))
  end

  # パターンの木と文字列を、表に平らにする。
  class Flattener
    EMPTY_RE = { kind: :eps, lo: 0, hi: 0, a: 0, b: 0 }.freeze

    def initialize
      @re = []
      @pool = []
    end

    def run(definition)
      rules = []
      modes = []
      kws = []
      definition[:modes].each_with_index do |mode, m|
        if mode[:delim]
          modes << mode_entry(mode)
        else
          modes << mode_entry(nil)
          mode[:rules].each { |rule| rules << rule_entry(RULE.merge(rule), m) }
          mode[:keywords].each { |w| kws << { mode: m, **string(w) } }
        end
      end
      @re << EMPTY_RE if @re.empty?
      { re: @re, rules: rules, modes: modes, kws: kws, pool: @pool.empty? ? [0] : @pool,
        alphabet: definition[:alphabet].bytes, examples: definition[:examples].map { |e| example(e) } }
    end

    private

    # 入力の例と、lex の結果。stack は終わったときの stack、unclosed は閉じていない scan_until の規則の番号。
    def example(entry)
      { inp: entry[:input].bytes, out: entry[:tokens], stack: entry.fetch(:stack, [0]),
        unclosed: entry.fetch(:unclosed, NO_RULE) }
    end

    # 子を先に置くので、子の番号は親より小さい。
    def node(tree)
      kind, x, y = tree
      entry = case kind
              when :set then { kind: :set, lo: x, hi: y, a: 0, b: 0 }
              when :star then { kind: :star, lo: 0, hi: 0, a: node(x), b: 0 }
              else { kind: kind, lo: 0, hi: 0, a: node(x), b: node(y) }
              end
      @re << entry
      @re.size - 1
    end

    def string(text)
      return { off: 0, len: 0 } if text.nil?

      @pool.concat(text.bytes)
      { off: @pool.size - text.bytesize, len: text.bytesize }
    end

    def escape(delim, esc)
      e = string(esc)
      { e_off: e[:off], e_len: e[:len],
        e_starts: !esc.nil? && esc.start_with?(delim), e_ends: !esc.nil? && esc.end_with?(delim) }
    end

    def rule_entry(rule, mode)
      root = rule[:scan] ? 0 : node(rule[:pattern])
      o = string(rule[:open])
      c = string(rule[:close])
      { mode: mode, scan: rule[:scan], root: root, skip: rule[:skip], kw: rule[:kw],
        push: rule[:push] || NO_PUSH, pop: rule[:pop],
        o_off: o[:off], o_len: o[:len], c_off: c[:off], c_len: c[:len],
        **escape(rule[:close], rule[:escape]) }
    end

    def mode_entry(mode)
      return { delim: false, d_off: 0, d_len: 0, e_off: 0, e_len: 0, e_starts: false, e_ends: false, skip: false, inner: 0 } if mode.nil?

      d = string(mode[:delim])
      { delim: true, d_off: d[:off], d_len: d[:len], **escape(mode[:delim], mode[:escape]),
        skip: mode[:skip], inner: mode[:inner] }
    end
  end
end
