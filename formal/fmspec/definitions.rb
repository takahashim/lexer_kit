# frozen_string_literal: true

# formal/fmspec/lexing.rb に渡す、字句解析の定義。
#
# 1つの定義から、fmspec の定数の表（tables）と、LexerKit の DSL の定義（build）の両方を作る。
# 名前の番号は、規則が 0 から 7、keyword が 8 から 10、delimited のテキストが 11 + モードの番号、INVALID が 15 である。
# DSL では、規則 i を R<i>、keyword k を K<k>、モード m の delimited を D<m>、モード m を m<m>（0 は default）と名付ける。
module LexingDefinitions # rubocop:disable Metrics/ModuleLength -- 定義の表を含む
  N = 4 # 入力の長さの上限
  NO_PUSH = 4
  NO_RULE = 8 # 閉じていない scan_until が「なし」
  INVALID = 15

  # パターンの木。DSL では Regexp になり、keyword は真になる（docs/semantics.ja.md の 6.2節）。
  module P
    module_function

    def eps = [:eps]
    def byte(char) = [:set, char.ord, char.ord]
    def range(first, last) = [:set, first.ord, last.ord]
    def cat(left, right) = [:cat, left, right]
    def alt(left, right) = [:alt, left, right]
    def star(a) = [:star, a]
    def plus(a) = cat(a, star(a))
  end

  # 規則の値の既定。pattern が String なら、DSL では String のパターンになり、keyword は偽になる。
  RULE = { scan: false, skip: false, push: nil, pop: false, open: nil, close: nil, escape: nil }.freeze

  WORD = P.plus(P.range("a", "b"))
  AS = P.plus(P.byte("a"))

  # 定義：alphabet（入力に使うバイト）、modes（モードの列。0 が default）、examples（入力と lex の結果の例）。
  # 通常のモードは rules と keywords を、delimited のモードは delim、escape、skip、inner を持つ。
  # 内側のモード inner は、その delimited のブロックの規則で、ほかから push しない。
  # 今の実装と違うことが分かっている定義には known を書く（docs/semantics.ja.md の 10節）。今はない。
  DEFINITIONS = {
    # 最長一致、先に並ぶ規則、skip、keyword、INVALID。
    keywords: {
      alphabet: "ab\" {",
      modes: [
        { rules: [
            { pattern: WORD },
            { pattern: "\"\"" },
            { pattern: P.alt(P.byte("\""), P.cat(P.byte("\""), P.byte("\""))) },
            { pattern: " ", skip: true }
          ],
          keywords: %w[ab b] }
      ],
      examples: [
        { input: "ab b", tokens: [[8, 0, 2], [9, 3, 1]] }, # keyword の ab と b。空白は skip
        { input: "aba", tokens: [[0, 0, 3]] }, # 最長一致。aba は keyword でない
        { input: "\"\"\"", tokens: [[1, 0, 2], [2, 2, 1]] }, # "" は規則 1 と 2 が長さ2で並び、先の 1
        { input: "{a", tokens: [[15, 0, 1], [0, 1, 1]] } # INVALID の1バイト
      ]
    },
    # 空の列に一致しうるパターン。長さ0の一致は候補にならない。
    empty_match: {
      alphabet: "abcd",
      modes: [
        { rules: [
            { pattern: P.cat(P.star(P.byte("a")), P.alt(P.eps, P.cat(P.byte("b"), P.byte("c")))) },
            { pattern: "b" }
          ],
          keywords: [] }
      ],
      examples: [
        { input: "bd", tokens: [[1, 0, 1], [15, 1, 1]] },
        { input: "abc", tokens: [[0, 0, 3]] },
        { input: "d", tokens: [[15, 0, 1]] }
      ]
    },
    # push と pop。
    modes: {
      alphabet: "ab{}",
      modes: [
        { rules: [
            { pattern: AS },
            { pattern: "b" },
            { pattern: "{", push: 1 },
            { pattern: "}", pop: true }
          ],
          keywords: [] },
        { rules: [
            { pattern: WORD },
            { pattern: "}", pop: true },
            { pattern: "{", push: 1 }
          ],
          keywords: %w[ab] }
      ],
      examples: [
        { input: "{ab}", tokens: [[2, 0, 1], [8, 1, 2], [5, 3, 1]] },
        { input: "{{}a", tokens: [[2, 0, 1], [6, 1, 1], [5, 2, 1], [4, 3, 1]], stack: [0, 1] },
        { input: "}}", tokens: [[3, 0, 1], [3, 1, 1]] }, # 要素が1つの stack の pop は何もしない
        { input: "ab", tokens: [[0, 0, 1], [1, 1, 1]] }
      ]
    },
    # keyword は、書いたモードの規則にだけ効く。
    keyword_mode: {
      alphabet: "ab{}",
      modes: [
        { rules: [
            { pattern: WORD },
            { pattern: "{", push: 1 }
          ],
          keywords: [] },
        { rules: [
            { pattern: WORD },
            { pattern: "}", pop: true }
          ],
          keywords: %w[ab] }
      ],
      examples: [
        { input: "ab", tokens: [[0, 0, 2]] },
        { input: "{ab}", tokens: [[1, 0, 1], [8, 1, 2], [3, 3, 1]] }
      ]
    },
    # scan_until。エスケープは、区切りで始まるものと終わるもの。
    scan_until: {
      alphabet: "ab\"\\",
      modes: [
        { rules: [
            { pattern: WORD },
            { scan: true, open: "\"", close: "\"", escape: "\\\"" },
            { scan: true, open: "a", close: "b", escape: "bb" }
          ],
          keywords: [] }
      ],
      examples: [
        { input: "\"\\\"\"", tokens: [[1, 0, 4]] }, # "\"" の \" は区切りにならない
        { input: "\"\\\"", tokens: [[1, 0, 3]], unclosed: 1 }, # "\" は閉じていない
        { input: "\"\"", tokens: [[1, 0, 2]] },
        { input: "a\"b", tokens: [[2, 0, 3]] }, # scan_until もトークン全体の長さで競う
        { input: "abb", tokens: [[0, 0, 3]] }, # 長さ3で並び、先の規則 0
        { input: "a\"bb", tokens: [[2, 0, 4]], unclosed: 2 } # bb は区切りにならない
      ]
    },
    # push で入る delimited のモード。エスケープは区切りで終わる。
    delimited_pushed: {
      alphabet: "a\"\\{}",
      modes: [
        { rules: [
            { pattern: "\"", push: 1 },
            { pattern: AS }
          ],
          keywords: [] },
        { delim: "{", escape: "\\{", skip: false, inner: 2 },
        { rules: [
            { pattern: AS },
            { pattern: "}", pop: true }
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
            { pattern: AS },
            { pattern: "}", pop: true },
            { pattern: " ", skip: true }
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
            { pattern: AS },
            { pattern: "}", pop: true }
          ],
          keywords: [] }
      ],
      examples: [
        { input: "a{a}", tokens: [[0, 2, 1], [1, 3, 1]] }
      ]
    }
  }.freeze

  module_function

  # 定義を、lexing.rb の定数の表にする。
  def tables(name)
    Flattener.new.run(DEFINITIONS.fetch(name))
  end

  # 定義の alphabet の上の、長さ N 以下のすべての列。
  def inputs(name)
    alphabet = DEFINITIONS.fetch(name)[:alphabet].bytes
    (0..N).flat_map { |len| alphabet.repeated_permutation(len).to_a }
  end

  # 定義の DSL のソース。LexerKit.build のブロックの中身である。
  def dsl(name)
    DslWriter.new(DEFINITIONS.fetch(name)).run
  end

  # 定義 name の DSL のモードの名前を、モードの番号にする。番号にならない名前は、そのまま返す。
  # default は 0、m<i> は i、delimited の内側のモード D<m>_inner は、モード m の inner である。
  def mode_number(name, mode)
    case mode.to_s
    when "default" then 0
    when /\Am(\d)\z/ then Regexp.last_match(1).to_i
    when /\AD(\d)_inner\z/ then DEFINITIONS.fetch(name)[:modes][Regexp.last_match(1).to_i][:inner]
    else mode
    end
  end

  # DSL のトークンの名前を、名前の番号にする。番号にならない名前は、そのまま返す。
  def name_number(name)
    case name.to_s
    when "INVALID" then INVALID
    when /\AR(\d)\z/ then Regexp.last_match(1).to_i
    when /\AK(\d)\z/ then 8 + Regexp.last_match(1).to_i
    when /\AD(\d)\z/ then 11 + Regexp.last_match(1).to_i
    else name
    end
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
        examples: definition[:examples].map { |e| example(e) } }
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
              when :eps then { kind: :eps, lo: 0, hi: 0, a: 0, b: 0 }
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
      pattern = rule[:pattern]
      root = if rule[:scan] then 0
             elsif pattern.is_a?(String) then node(pattern.bytes.map { |b| [:set, b, b] }.reduce { |a, b| [:cat, a, b] })
             else node(pattern)
             end
      o = string(rule[:open])
      c = string(rule[:close])
      { mode: mode, scan: rule[:scan], root: root, skip: rule[:skip], kw: !rule[:scan] && !pattern.is_a?(String),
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

  # 定義を、LexerKit の DSL のソースにする（docs/semantics.ja.md の 6節の写しの逆）。
  class DslWriter
    def initialize(definition)
      @modes = definition[:modes]
      @inner = @modes.filter_map { |mode| mode[:inner] if mode[:delim] }
      @numbers = {}.compare_by_identity
      @modes.each do |mode|
        next if mode[:delim]

        mode[:rules].each { |rule| @numbers[rule] = @numbers.size }
      end
      # keyword は、Flattener の kws と同じくモードの番号の順に番号を付ける。DSL では内側のモードを
      # delimited のブロックに書くので、書く順序がモードの番号の順と違うことがある。
      @keyword_numbers = {}
      @modes.each_with_index do |mode, m|
        next if mode[:delim]

        mode[:keywords].each_index { |k| @keyword_numbers[[m, k]] = @keyword_numbers.size }
      end
    end

    def run
      @modes.each_index.filter_map do |m|
        next if @inner.include?(m)

        m.zero? ? body(m) : "mode :m#{m} do\n#{body(m)}\nend"
      end.join("\n")
    end

    private

    def body(index)
      mode = @modes[index]
      if mode[:delim]
        options = { delimiter: mode[:delim], escape: mode[:escape], skip: mode[:skip] }.compact
        "delimited :D#{index}, #{args(options)} do\n#{body(mode[:inner])}\nend"
      else
        lines = mode[:rules].map { |rule| rule_line(RULE.merge(rule), @numbers.fetch(rule)) }
        lines += mode[:keywords].each_with_index.map { |w, k| "keyword :K#{@keyword_numbers.fetch([index, k])}, #{w.inspect}" }
        lines.join("\n")
      end
    end

    def rule_line(rule, i)
      if rule[:scan]
        options = { open: rule[:open], close: rule[:close], escape: rule[:escape], skip: rule[:skip] }.compact
        return "scan_until :R#{i}, #{args(options)}"
      end

      pattern = rule[:pattern].is_a?(String) ? rule[:pattern].inspect : "/#{regexp(rule[:pattern])}/"
      options = { skip: (true if rule[:skip]), push: (:"m#{rule[:push]}" if rule[:push]), pop: (true if rule[:pop]) }.compact
      ["token :R#{i}", pattern, (args(options) unless options.empty?)].compact.join(", ")
    end

    def args(options) = options.map { |key, value| "#{key}: #{value.inspect}" }.join(", ")

    def regexp(tree)
      kind, x, y = tree
      case kind
      when :eps then ""
      when :set then x == y ? hex(x) : "[#{hex(x)}-#{hex(y)}]"
      when :cat then "(?:#{regexp(x)})(?:#{regexp(y)})"
      when :alt then "(?:#{regexp(x)}|#{regexp(y)})"
      when :star then "(?:#{regexp(x)})*"
      end
    end

    def hex(byte) = format("\\x%02X", byte)
  end
end
