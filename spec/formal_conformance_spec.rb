# frozen_string_literal: true

require_relative "../lib/lexer_kit"

# Conformance tests: bridge the TLA+ specifications (formal/tla/) to the real
# implementation.
#
# The TLA+ specs verify an *abstract model* of the lexer; there is no automatic
# link between that model and the Rust code (the "refinement gap"). For the
# specs that Kani cannot reach (multi-step / integration properties such as
# EndToEnd), these tests re-run the exact concrete examples the TLA+ model
# checked through the real LexerKit pipeline and assert the same result.
#
# If the implementation drifts from a spec, the matching example here fails,
# surfacing the divergence. See formal/README.md ("保守方針") for the policy.
RSpec.describe "Formal spec conformance" do
  # Mirrors formal/tla/EndToEnd.tla: the exact lexer that spec model-checks
  # (LIT_AA vs WORD collision, keyword lookup, "<"/">" nested string mode, skip).
  describe "EndToEnd.tla lexer" do
    let(:lexer) do
      compiled = LexerKit.build do
        token :LIT, "aa"                 # literal; defined first, wins length ties
        token :WORD, /[ab]+/             # run (maximal munch)
        keyword :KW, "ab"                # WORD text "ab" resolves to KW
        token :LANGLE, "<", push: :str   # open, push string mode
        token :SPACE, "s", skip: true    # skip
        mode :str do
          token :CONTENT, /[ab]+/
          token :LANGLE, "<", push: :str # nested push (depth >= 2)
          token :RANGLE, ">", pop: true  # close, pop
          token :SPACE, "s", skip: true
        end
      end.compile
      compiled.load_native!
      compiled
    end

    def names(input)
      lexer.tokenize(input).map(&:name)
    end

    it "resolves the literal/run collision by definition order (aa -> LIT)" do
      # CollisionResolved: len-2 "aa" matches both LIT and WORD; LIT wins.
      expect(names("aa")).to eq([:LIT])
    end

    it "prefers the longer run over the literal (aab -> WORD)" do
      # LongestMatch: WORD run of length 3 beats the length-2 literal.
      expect(names("aab")).to eq([:WORD])
    end

    it "applies keyword lookup (ab -> KW)" do
      # KeywordCorrect: WORD text "ab" is remapped to the keyword token.
      expect(names("ab")).to eq([:KW])
    end

    it "handles nested string modes to depth >= 2 (<a<b>>)" do
      # ModeWellFormed + nesting: push twice, pop twice, back to default.
      expect(names("<a<b>>")).to eq(%i[LANGLE CONTENT LANGLE CONTENT RANGLE RANGLE])
    end

    it "skips SPACE tokens (a s a -> two WORDs)" do
      # skip action emits nothing; the two runs remain, no token for "s".
      expect(names("asa")).to eq(%i[WORD WORD])
    end

    it "applies the keyword only in the mode it belongs to (<ab> -> CONTENT)" do
      # KeywordCorrect: KW belongs to default (semantics.ja.md 4.3), so CONTENT in STR stays CONTENT.
      expect(names("<ab>")).to eq(%i[LANGLE CONTENT RANGLE])
    end

    it "gives a one-byte INVALID for a byte no rule of the mode matches (>a -> INVALID WORD)" do
      # ">" is a rule of STR only: in default it is INVALID, one byte (semantics.ja.md 4.1).
      expect(names(">a")).to eq(%i[INVALID WORD])
    end
  end
end
