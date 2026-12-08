# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Builder::ConflictDetector do
  describe "#detect" do
    it "detects identical literal patterns" do
      builder = LexerKit.build do
        token :ARROW1, "->"
        token :ARROW2, "->"
      end

      conflicts = builder.check_conflicts
      expect(conflicts.size).to eq(1)
      expect(conflicts[0].type).to eq(:identical)
      expect(conflicts[0].description).to include("identical")
    end

    it "detects prefix relationships" do
      builder = LexerKit.build do
        token :MINUS, "-"
        token :ARROW, "->"
      end

      conflicts = builder.check_conflicts
      expect(conflicts.size).to eq(1)
      expect(conflicts[0].type).to eq(:prefix)
      expect(conflicts[0].description).to include("prefix")
    end

    it "detects literal matching regex" do
      builder = LexerKit.build do
        token :IF, "if"
        token :IDENT, /[a-z]+/
      end

      conflicts = builder.check_conflicts
      expect(conflicts.size).to eq(1)
      expect(conflicts[0].type).to eq(:literal_matches_regex)
      expect(conflicts[0].token1).to eq(:IF)
      expect(conflicts[0].token2).to eq(:IDENT)
    end

    it "detects overlapping regex patterns" do
      builder = LexerKit.build do
        token :WORD, /[a-z]+/
        token :ALPHA, /[a-zA-Z]+/
      end

      conflicts = builder.check_conflicts
      # "abc" matches both WORD and ALPHA
      expect(conflicts).not_to be_empty
      expect(conflicts[0].type).to eq(:regex_overlap)
    end

    it "does not report conflicts for non-overlapping patterns" do
      builder = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
        token :NUMBER, /[0-9]+/
        token :IDENT, /[a-zA-Z]+/
      end

      conflicts = builder.check_conflicts
      expect(conflicts).to be_empty
    end

    it "does not report conflicts for the same token defined in different modes" do
      builder = LexerKit.build do
        token :DQUOTE, '"', push: :string

        mode :string do
          token :CONTENT, /[^"]+/
          token :DQUOTE, '"', pop: true
        end
      end

      # The two DQUOTE tokens are in different modes, so no conflict
      conflicts = builder.check_conflicts
      identical_dquote = conflicts.select { |c| c.token1 == :DQUOTE && c.token2 == :DQUOTE }
      expect(identical_dquote).to be_empty
    end

    it "handles keyword conflicts with identifiers" do
      builder = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
      end

      # Keywords are handled by KEYWORD_LOOKUP, not as separate patterns
      # So there should be no conflict reported
      conflicts = builder.check_conflicts
      expect(conflicts).to be_empty
    end
  end

  describe "#check_conflicts!" do
    it "prints warnings to the specified IO" do
      builder = LexerKit.build do
        token :A, "a"
        token :B, "a"
      end

      output = StringIO.new
      builder.check_conflicts!(io: output)
      expect(output.string).to include("warning:")
      expect(output.string).to include("identical")
    end
  end

  describe "real-world patterns" do
    it "detects common JSON lexer conflicts" do
      builder = LexerKit.build do
        token :TRUE, "true"
        token :FALSE, "false"
        token :NULL, "null"
        token :IDENT, /[a-z]+/ # This would conflict with keywords
      end

      conflicts = builder.check_conflicts
      # true, false, null all match IDENT
      expect(conflicts.size).to eq(3)
      expect(conflicts.map(&:type)).to all(eq(:literal_matches_regex))
    end

    it "detects operator prefix conflicts" do
      builder = LexerKit.build do
        token :PLUS, "+"
        token :PLUS_PLUS, "++"
        token :PLUS_EQ, "+="
        token :MINUS, "-"
        token :MINUS_MINUS, "--"
        token :ARROW, "->"
      end

      conflicts = builder.check_conflicts
      # All + patterns share prefix, all - patterns share prefix
      plus_conflicts = conflicts.select { |c| c.token1.to_s.start_with?("PLUS") || c.token2.to_s.start_with?("PLUS") }
      minus_conflicts = conflicts.select { |c| c.token1.to_s.start_with?("MINUS") || c.token2.to_s.start_with?("MINUS") || c.token1 == :ARROW || c.token2 == :ARROW }

      expect(plus_conflicts).not_to be_empty
      expect(minus_conflicts).not_to be_empty
    end
  end

  describe "patterns of other kinds" do
    it "skips a delimited token, which has no pattern" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :text
        mode :text do
          delimited :TEXT, delimiter: "}" do
            token :X, "x"
          end
        end
      end
      expect { builder.check_conflicts }.not_to raise_error
    end

    it "skips a scan_until token, which has no pattern" do
      builder = LexerKit.build do
        token :WORD, /[a-z]+/
        token :SLASH, "/"
        scan_until :COMMENT, open: "/*", close: "*/"
      end
      expect(builder.check_conflicts).to be_empty
    end

    it "compares a literal with a utf8_range token as regexes" do
      builder = LexerKit.build do
        token :LP, "("
        token :KANA, LexerKit.utf8_range("あ".."ん")
        token :A, "あ"
      end
      pairs = builder.check_conflicts.map { |c| [c.token1, c.token2] }
      expect(pairs).to include(%i[KANA A])
      expect(pairs).not_to include(%i[LP KANA])
    end

    it "reports a literal only when the regex matches all of it" do
      builder = LexerKit.build do
        token :A1, "a1"
        token :DIGIT, /\d/
      end
      expect(builder.check_conflicts).to be_empty
    end
  end
end
