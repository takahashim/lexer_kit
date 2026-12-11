# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::DFA do
  describe "RegexParser" do
    it "parses simple literals" do
      parser = LexerKit::DFA::RegexParser.new("abc")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Concat)
      expect(ast.children.length).to eq(3)
    end

    it "parses character classes" do
      parser = LexerKit::DFA::RegexParser.new("[a-z]")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::CharClass)
      expect(ast.ranges).to eq([[97, 122]])
      expect(ast.negated).to be false
    end

    it "parses negated character classes" do
      parser = LexerKit::DFA::RegexParser.new("[^0-9]")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::CharClass)
      expect(ast.negated).to be true
    end

    it "parses quantifiers" do
      parser = LexerKit::DFA::RegexParser.new("a+")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Quantifier)
      expect(ast.min).to eq(1)
      expect(ast.max).to be_nil
    end

    it "parses alternation" do
      parser = LexerKit::DFA::RegexParser.new("a|b")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Alternation)
      expect(ast.children.length).to eq(2)
    end

    it "parses groups" do
      parser = LexerKit::DFA::RegexParser.new("(ab)+")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Quantifier)
      expect(ast.child).to be_a(LexerKit::DFA::RegexAST::Group)
    end

    it "parses escape sequences" do
      parser = LexerKit::DFA::RegexParser.new("\\d+")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Quantifier)
      expect(ast.child).to be_a(LexerKit::DFA::RegexAST::CharClass)
    end

    it "parses non-capturing groups (?:...)" do
      parser = LexerKit::DFA::RegexParser.new("(?:ab)+")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Quantifier)
      expect(ast.child).to be_a(LexerKit::DFA::RegexAST::Group)
    end

    it "parses complex pattern with non-capturing groups" do
      # JSON string pattern
      parser = LexerKit::DFA::RegexParser.new('"(?:[^"\\\\]|\\\\.)*"')
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Concat)
    end

    it "parses nested non-capturing groups" do
      parser = LexerKit::DFA::RegexParser.new("(?:a(?:bc)?)+")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Quantifier)
    end

    it "refuses a count quantifier with no count, which Ruby reads as literal text" do
      { "a{}" => "{}", "a{,}" => "{,}", "a{x}" => "{", "a{" => "{" }.each do |pattern, quoted|
        expect { LexerKit::DFA::RegexParser.new(pattern).parse }
          .to raise_error(LexerKit::ParseError, /\A#{Regexp.escape(quoted)} has no count/)
      end
      expect(LexerKit::DFA::RegexParser.new("a{,2}").parse).to have_attributes(min: 0, max: 2)
    end

    it "raises error for unsupported group extensions" do
      parser = LexerKit::DFA::RegexParser.new("(?=abc)")
      expect { parser.parse }.to raise_error(LexerKit::ParseError, /unsupported group extension/)
    end

    describe "ParseError" do
      it "includes source and position" do
        parser = LexerKit::DFA::RegexParser.new("(a|b))")
        expect { parser.parse }.to raise_error(LexerKit::ParseError) do |e|
          expect(e.source).to be_a(LexerKit::Core::Source)
          expect(e.source.bytes).to eq("(a|b))".b)
          expect(e.position).to eq(5)
        end
      end

      it "provides diagnostic object" do
        parser = LexerKit::DFA::RegexParser.new("(?=abc)")
        expect { parser.parse }.to raise_error(LexerKit::ParseError) do |e|
          expect(e.diagnostic).to be_a(LexerKit::Core::Diagnostic)
          expect(e.diagnostic.level).to eq(:error)
        end
      end

      describe "render output" do
        def expect_error_render(pattern, message:, position:, check_pattern: true)
          parser = LexerKit::DFA::RegexParser.new(pattern)
          expect { parser.parse }.to raise_error(LexerKit::ParseError) do |e|
            rendered = e.render(color: false)
            expect(rendered).to include(message)
            expect(rendered.force_encoding("UTF-8")).to include(pattern) if check_pattern
            expect(rendered).to include("1:#{position}")
            expect(rendered).to include("^")
          end
        end

        it "renders unexpected character error" do
          expect_error_render("(a|b))", message: "unexpected character", position: 6)
        end

        it "renders unsupported group extension error" do
          expect_error_render("(?=abc)", message: "unsupported group extension", position: 3)
        end

        it "renders unexpected token at start" do
          expect_error_render("*abc", message: "unexpected '*'", position: 1)
        end

        it "renders unexpected token - plus" do
          expect_error_render("+abc", message: "unexpected '+'", position: 1)
        end

        it "renders unexpected token - question" do
          expect_error_render("?abc", message: "unexpected '?'", position: 1)
        end

        it "renders missing closing parenthesis" do
          expect_error_render("(abc", message: "expected ')'", position: 5)
        end

        it "renders missing closing bracket" do
          expect_error_render("[abc", message: "expected ']'", position: 5)
        end

        it "renders trailing backslash" do
          expect_error_render("abc\\", message: "unexpected end of pattern", position: 5)
        end

        it "renders invalid hex escape" do
          expect_error_render("\\xGG", message: "expected hex digit", position: 3)
        end

        it "renders mixed byte and multibyte range" do
          # [a-あ] = 1 + 1 + 1 + 3 bytes before error, column = 7
          expect_error_render("[a-あ]", message: "mixed byte and multibyte range", position: 7)
        end

        it "renders negated char class with multibyte" do
          # [^あ] = 1 + 1 + 3 bytes, then ] expected, column = 7
          expect_error_render("[^あ]", message: "negated char class with multibyte", position: 7)
        end

        it "renders invalid multibyte range" do
          # [い-あ] = 1 + 3 + 1 + 3 bytes before error, column = 9
          expect_error_render("[い-あ]", message: "invalid multibyte range", position: 9)
        end

        it "renders missing closing brace in quantifier" do
          expect_error_render("a{3", message: "expected '}'", position: 4)
        end

        it "renders error in nested group" do
          expect_error_render("(a(b)", message: "expected ')'", position: 6)
        end
      end

      describe "diagnostic format" do
        it "formats single character error with caret" do
          parser = LexerKit::DFA::RegexParser.new("abc)")
          expect { parser.parse }.to raise_error(LexerKit::ParseError) do |e|
            lines = e.render(color: false).lines.map(&:chomp)
            expect(lines[0]).to match(/^1:4: error: unexpected character/)
            expect(lines[1]).to eq(" 1 | abc)")
            expect(lines[2]).to eq("   |    ^")
          end
        end

        it "formats error at start of pattern" do
          parser = LexerKit::DFA::RegexParser.new("*")
          expect { parser.parse }.to raise_error(LexerKit::ParseError) do |e|
            lines = e.render(color: false).lines.map(&:chomp)
            expect(lines[0]).to match(/^1:1: error: unexpected '\*'/)
            expect(lines[1]).to eq(" 1 | *")
            expect(lines[2]).to eq("   | ^")
          end
        end

        it "formats error at end of pattern" do
          parser = LexerKit::DFA::RegexParser.new("abc\\")
          expect { parser.parse }.to raise_error(LexerKit::ParseError) do |e|
            lines = e.render(color: false).lines.map(&:chomp)
            expect(lines[0]).to match(/^1:5: error: unexpected end of pattern/)
            expect(lines[1]).to eq(" 1 | abc\\")
            expect(lines[2]).to eq("   |     ^")
          end
        end
      end
    end

    describe "Meta" do
      it "has to_s with span" do
        meta = LexerKit::DFA::RegexAST::Meta.new(span: [0, 3], literal_text: nil, codepoint: nil, bytes: nil)
        expect(meta.to_s).to include("span=[0, 3]")
      end

      it "has to_s with literal_text" do
        meta = LexerKit::DFA::RegexAST::Meta.new(span: [0, 3], literal_text: "abc", codepoint: nil, bytes: nil)
        expect(meta.to_s).to include("text=\"abc\"")
      end

      it "has to_s with codepoint" do
        meta = LexerKit::DFA::RegexAST::Meta.new(span: [0, 1], literal_text: nil, codepoint: 0x61, bytes: nil)
        expect(meta.to_s).to include("cp=U+61")
      end
    end
  end

  describe "NFA" do
    it "builds from simple literal" do
      ast = LexerKit::DFA::RegexParser.new("a").parse
      nfa = LexerKit::DFA::NFA.from_ast(ast, 0)
      expect(nfa.start_state).not_to be_nil
      expect(nfa.accept_state).not_to be_nil
    end

    it "builds from character class" do
      ast = LexerKit::DFA::RegexParser.new("[a-c]").parse
      nfa = LexerKit::DFA::NFA.from_ast(ast, 0)
      # Should have transitions for a, b, c
      transitions = nfa.transitions[nfa.start_state]
      bytes = transitions.map { |input, _| input }.uniq.sort
      expect(bytes).to eq([97, 98, 99])
    end
  end

  describe "compile_regex" do
    it "compiles simple pattern" do
      dfa = LexerKit::DFA.compile_regex(LexerKit::DFA::RegexAST::Regex.parse(/abc/), 1)
      expect(dfa).to be_a(LexerKit::IR::DFATable)
      expect(dfa.state_count).to be > 0
    end

    it "compiles pattern with quantifiers" do
      dfa = LexerKit::DFA.compile_regex(LexerKit::DFA::RegexAST::Regex.parse(/[a-z]+/), 1)
      expect(dfa).to be_a(LexerKit::IR::DFATable)
    end

    it "compiles pattern with alternation" do
      dfa = LexerKit::DFA.compile_regex(LexerKit::DFA::RegexAST::Regex.parse(/foo|bar/), 1)
      expect(dfa).to be_a(LexerKit::IR::DFATable)
    end
  end

  describe "DFA execution" do
    it "matches simple pattern" do
      dfa = LexerKit::DFA.compile_regex(LexerKit::DFA::RegexAST::Regex.parse(/abc/), 0)

      # Test state transitions
      state = 1 # Start state (not 0, which is dead state)
      "abc".each_byte do |byte|
        state = dfa.transition(state, byte)
      end

      expect(dfa.accept(state)).to eq(0)
    end

    it "matches identifier pattern" do
      dfa = LexerKit::DFA.compile_regex(LexerKit::DFA::RegexAST::Regex.parse(/[a-z][a-z0-9]*/), 0)

      state = 1
      "hello123".each_byte do |byte|
        state = dfa.transition(state, byte)
        break if state == 0
      end

      expect(dfa.accept(state)).to eq(0)
    end
  end

  describe "Builder with regex tokens" do
    it "compiles lexer with regex tokens" do
      builder = LexerKit.build do
        token :IDENT, /[a-z][a-z0-9]*/
        token :NUMBER, /[0-9]+/
      end

      compiled = builder.compile
      expect(compiled.dfa_tables.size).to be >= 2
    end
  end

  describe "RegexParser escape sequences" do
    it "handles \\n correctly" do
      parser = LexerKit::DFA::RegexParser.new("\\n")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x0A)
    end

    it "handles \\t correctly" do
      parser = LexerKit::DFA::RegexParser.new("\\t")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x09)
    end

    it "handles \\v correctly" do
      parser = LexerKit::DFA::RegexParser.new("\\v")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x0B)
    end

    it "handles \\f correctly" do
      parser = LexerKit::DFA::RegexParser.new("\\f")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x0C)
    end

    it "handles \\0 correctly" do
      parser = LexerKit::DFA::RegexParser.new("\\0")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x00)
    end

    it "handles escape sequences in character class" do
      parser = LexerKit::DFA::RegexParser.new("[\\t\\v\\f]")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::CharClass)
      expect(ast.ranges).to include([0x09, 0x09]) # \t
      expect(ast.ranges).to include([0x0B, 0x0B]) # \v
      expect(ast.ranges).to include([0x0C, 0x0C]) # \f
    end

    it "handles \\uHHHH Unicode escape" do
      parser = LexerKit::DFA::RegexParser.new("\\u0041") # 'A'
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x41)
    end

    it "handles \\xHH hex escape" do
      parser = LexerKit::DFA::RegexParser.new("\\x41") # 'A'
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.byte).to eq(0x41)
    end

    it "handles Unicode escapes in character class" do
      parser = LexerKit::DFA::RegexParser.new("[\\u0020\\u00A0]") # space and NBSP
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Alternation)
      expect(ast.children.length).to eq(2)
      ascii = ast.children.find { |child| child.is_a?(LexerKit::DFA::RegexAST::CharClass) }
      utf8 = ast.children.find { |child| child.is_a?(LexerKit::DFA::RegexAST::Concat) }
      expect(ascii).not_to be_nil
      expect(ascii.ranges).to include([0x20, 0x20])
      expect(utf8).not_to be_nil
      expect(utf8.children.map(&:byte)).to eq([0xC2, 0xA0])
    end

    it "attaches meta for literals" do
      parser = LexerKit::DFA::RegexParser.new("a")
      ast = parser.parse
      expect(ast.meta.literal_text).to eq("a")
      expect(ast.meta.bytes).to eq([0x61])
      expect(ast.meta.codepoint).to eq(0x61)
      expect(ast.meta.span).to eq([0, 1])
    end

    it "attaches meta for multibyte literals" do
      parser = LexerKit::DFA::RegexParser.new("あ")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Concat)
      expect(ast.meta.literal_text).to eq("あ")
      expect(ast.meta.codepoint).to eq("あ".ord)
      expect(ast.meta.bytes).to eq("あ".bytes)
      expect(ast.meta.span).to eq([0, 3]) # byte span: "あ" = 3 bytes
    end

    it "attaches meta for character class" do
      parser = LexerKit::DFA::RegexParser.new("[a]")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::CharClass)
      expect(ast.meta.literal_text).to eq("[a]")
      expect(ast.meta.span).to eq([0, 3])
    end

    it "handles 3-byte UTF-8 characters (hiragana)" do
      parser = LexerKit::DFA::RegexParser.new("あ")
      ast = parser.parse
      # あ = U+3042 = 0xE3 0x81 0x82 in UTF-8
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Concat)
      expect(ast.children.length).to eq(3)
      expect(ast.children.map(&:byte)).to eq([0xE3, 0x81, 0x82])
    end

    it "handles 4-byte UTF-8 characters (emoji)" do
      parser = LexerKit::DFA::RegexParser.new("😀")
      ast = parser.parse
      # 😀 = U+1F600 = 0xF0 0x9F 0x98 0x80 in UTF-8
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Concat)
      expect(ast.children.length).to eq(4)
      expect(ast.children.map(&:byte)).to eq([0xF0, 0x9F, 0x98, 0x80])
    end

    it "handles multi-byte characters in character class" do
      parser = LexerKit::DFA::RegexParser.new("[あい]")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Alternation)
      expect(ast.children.length).to eq(2)
      ast.children.each do |child|
        expect(child).to be_a(LexerKit::DFA::RegexAST::Concat)
        expect(child.children.length).to eq(3)
      end
    end

    it "rejects negated character class with multi-byte characters" do
      parser = LexerKit::DFA::RegexParser.new("[^あ]")
      expect { parser.parse }.to raise_error(LexerKit::ParseError, /negated char class/)
    end

    it "rejects mixed byte and multi-byte ranges in character class" do
      parser = LexerKit::DFA::RegexParser.new("[a-あ]")
      expect { parser.parse }.to raise_error(LexerKit::ParseError, /mixed byte and multibyte range/)
    end

    it "handles multi-byte ranges in character class" do
      parser = LexerKit::DFA::RegexParser.new("[あ-い]")
      ast = parser.parse
      expect([LexerKit::DFA::RegexAST::Alternation, LexerKit::DFA::RegexAST::Concat]).to include(ast.class)
    end
  end

  describe "case-insensitive matching" do
    it "parses literal without case folding (AST is source-faithful)" do
      parser = LexerKit::DFA::RegexParser.new("abc")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::Concat)
      # Each letter is a Literal node (not CharClass)
      expect(ast.children[0]).to be_a(LexerKit::DFA::RegexAST::Literal)
      expect(ast.children[0].byte).to eq(0x61) # 'a'
    end

    it "applies case folding at NFA construction" do
      parser = LexerKit::DFA::RegexParser.new("[a-z]")
      ast = parser.parse
      expect(ast).to be_a(LexerKit::DFA::RegexAST::CharClass)
      # AST contains only a-z (source-faithful)
      expect(ast.ranges).to eq([[0x61, 0x7A]])

      # NFA with case_insensitive expands to include A-Z
      nfa = LexerKit::DFA::NFA.from_ast(ast, 0, case_insensitive: true)
      first_bytes = nfa.first_byte_set
      expect(first_bytes).to include(0x61) # a
      expect(first_bytes).to include(0x41) # A
    end

    it "compiles case-insensitive regex via /i flag" do
      dfa = LexerKit::DFA.compile_regex(LexerKit::DFA::RegexAST::Regex.parse(/abc/i), 0)
      expect(dfa).to be_a(LexerKit::IR::DFATable)

      # Should match both lowercase and uppercase
      test_match = lambda { |str|
        state = 1
        str.each_byte { |b| state = dfa.transition(state, b) }
        dfa.accept(state) == 0
      }

      expect(test_match.call("abc")).to be true
      expect(test_match.call("ABC")).to be true
      expect(test_match.call("AbC")).to be true
      expect(test_match.call("xyz")).to be false
    end

    it "works in full lexer with /i flag" do
      lexer = LexerKit.build do
        token :SELECT, /select/i
        token :IDENT, /[a-zA-Z]+/
      end.compile

      test_input = lambda { |str|
        result = nil
        lexer.lowlevel_each(str) do |tok, _, _|
          result = lexer.token_name(tok)
          break
        end
        result
      }

      expect(test_input.call("select")).to eq(:SELECT)
      expect(test_input.call("SELECT")).to eq(:SELECT)
      expect(test_input.call("SeLeCt")).to eq(:SELECT)
      expect(test_input.call("hello")).to eq(:IDENT)
    end

    it "does not share a DFA between the same source with and without /i" do
      lexer = LexerKit.build do
        token :A, /fo+/, push: :upper
        mode :upper do
          token :B, /fo+/i, pop: true
        end
      end.compile

      expect(lexer.tokenize("fooFOO").map(&:name)).to eq([:A, :B])
    end
  end

  describe "first_byte_set" do
    it "computes first bytes for simple literal pattern" do
      first_bytes = LexerKit::DFA.first_byte_set(LexerKit::DFA::RegexAST::Regex.parse("abc"))
      expect(first_bytes).to eq(Set[97]) # 'a'
    end

    it "computes first bytes for character class" do
      first_bytes = LexerKit::DFA.first_byte_set(LexerKit::DFA::RegexAST::Regex.parse(/[abc]/))
      expect(first_bytes).to eq(Set[97, 98, 99]) # a, b, c
    end

    it "computes first bytes for alternation" do
      first_bytes = LexerKit::DFA.first_byte_set(LexerKit::DFA::RegexAST::Regex.parse(/abc|xyz/))
      expect(first_bytes).to eq(Set[97, 120]) # 'a', 'x'
    end

    it "computes first bytes for pattern starting with slash" do
      first_bytes = LexerKit::DFA.first_byte_set(LexerKit::DFA::RegexAST::Regex.parse(%r{//[^\n]*}))
      expect(first_bytes).to eq(Set[47]) # '/'
    end
  end

  describe "regex vs literal prefix conflict" do
    it "matches longer regex when literal is prefix" do
      lexer = LexerKit.build do
        token :LINE_COMMENT, %r{//[^\n]*}
        token :SLASH, "/"
        token :IDENT, /[a-z]+/
        token :WS, /[ \t\n]+/, skip: true
      end.compile

      tokens = []
      lexer.lowlevel_each("// comment\nhello / world") do |tok, start, len|
        tokens << [lexer.token_name(tok), start, len]
      end

      expect(tokens).to eq([
        [:LINE_COMMENT, 0, 10],
        [:IDENT, 11, 5],
        [:SLASH, 17, 1],
        [:IDENT, 19, 5]
      ])
    end

    it "matches single slash when not followed by another" do
      lexer = LexerKit.build do
        token :LINE_COMMENT, %r{//[^\n]*}
        token :SLASH, "/"
        token :IDENT, /[a-z]+/
        token :WS, /[ \t\n]+/, skip: true
      end.compile

      tokens = []
      lexer.lowlevel_each("a / b") do |tok, start, len|
        tokens << [lexer.token_name(tok), start, len]
      end

      expect(tokens).to eq([
        [:IDENT, 0, 1],
        [:SLASH, 2, 1],
        [:IDENT, 4, 1]
      ])
    end

    it "matches block comments with /* and */" do
      lexer = LexerKit.build do
        token :BLOCK_COMMENT, %r{/\*[^*]*\*+([^/*][^*]*\*+)*/}
        token :SLASH, "/"
        token :STAR, "*"
        token :IDENT, /[a-z]+/
        token :WS, /[ \t\n]+/, skip: true
      end.compile

      tokens = []
      lexer.lowlevel_each("/* comment */ a * b / c") do |tok, _start, _len|
        tokens << lexer.token_name(tok)
      end

      expect(tokens).to eq([:BLOCK_COMMENT, :IDENT, :STAR, :IDENT, :SLASH, :IDENT])
    end
  end

  describe "regex syntax" do
    def lex(pattern, input)
      LexerKit.build { token :T, pattern }.compile.tokenize(input).map { |t| [t.name, t.text] }
    end

    it "reads \\d, \\w and \\s inside a character class as their ranges" do
      expect(lex(/[\d.]+/, "12.5")).to eq([[:T, "12.5"]])
      expect(lex(/[\d.]+/, "d")).to eq([[:INVALID, "d"]])
      expect(lex(/[\w-]+/, "a_b-1")).to eq([[:T, "a_b-1"]])
      expect(lex(/[\s,]+/, " ,\t")).to eq([[:T, " ,\t"]])
    end

    it "reads \\b as backspace only inside a character class" do
      expect(lex(/[\b]/, "\b")).to eq([[:T, "\b"]])
      expect { LexerKit.build { token :T, /\b/ }.compile }
        .to raise_error(LexerKit::ParseError, /unsupported escape \\b/)
    end

    it "matches each byte of a BINARY pattern as itself" do
      pattern = Regexp.new("\x82".b)
      expect(pattern.encoding).to eq(Encoding::BINARY)
      tokens = LexerKit.build { token :T, pattern }.compile.tokenize("\x82".b)
      expect(tokens.map { |t| [t.name, t.text.bytes] }).to eq([[:T, [0x82]]])
    end

    def provider_with(ast)
      provider = Object.new
      provider.define_singleton_method(:to_ast) { ast }
      provider.extend(LexerKit::RegexAstProvider)
      provider
    end

    it "accepts a RegexAstProvider whose AST is well-formed" do
      ast = LexerKit::DFA::RegexAST::Literal.new(byte: 0x61, meta: nil)
      expect(lex(provider_with(ast), "a")).to eq([[:T, "a"]])
    end

    it "rejects a RegexAstProvider whose AST is malformed" do
      literal = LexerKit::DFA::RegexAST::Literal
      char_class = LexerKit::DFA::RegexAST::CharClass
      quantifier = LexerKit::DFA::RegexAST::Quantifier
      bad_asts = [
        literal.new(byte: 999, meta: nil),
        char_class.new(ranges: [[10, 5]], negated: false, meta: nil),
        char_class.new(ranges: [[0, 300]], negated: false, meta: nil),
        quantifier.new(child: literal.new(byte: 0x61, meta: nil), min: 3, max: 2, greedy: true, meta: nil),
        "a"
      ]
      bad_asts.each do |ast|
        pattern = provider_with(ast)
        expect { LexerKit.build { token :T, pattern }.compile }
          .to raise_error(LexerKit::ParseError, /invalid pattern AST/), "expected #{ast.inspect} to be rejected"
      end
    end

    it "rejects syntax it would otherwise read as something else" do
      [/\h/, /\A/, /a\z/, /\Z/, /\b/, /\B/, /\p{L}/, Regexp.new("(a)\\1"), /^a/, /a$/,
       /[[:alpha:]]/, Regexp.new("[a[b]]"), /[a&&b]/, Regexp.new("[\\D]"), /a/x, /a/m].each do |pattern|
        expect { LexerKit.build { token :T, pattern }.compile }
          .to raise_error(LexerKit::ParseError), "expected #{pattern.inspect} to be rejected"
      end
    end

    it "still reads an escaped punctuation character or non-ASCII character as itself" do
      expect(lex(Regexp.new("\\.\\-\\["), ".-[")).to eq([[:T, ".-["]])
      expect(lex(Regexp.new("\\あ"), "あ")).to eq([[:T, "あ"]])
    end

    it "reads an empty alternative and an empty group as the empty sequence" do
      expect(lex(/(a|)b/, "b")).to eq([[:T, "b"]])
      expect(lex(/(a|)b/, "ab")).to eq([[:T, "ab"]])
      expect(lex(/a(|b)/, "a")).to eq([[:T, "a"]])
      expect(lex(/()a/, "a")).to eq([[:T, "a"]])
      expect(lex(/(?:)a/, "a")).to eq([[:T, "a"]])
      expect(lex(/a()/, "a")).to eq([[:T, "a"]])
    end
  end
end
