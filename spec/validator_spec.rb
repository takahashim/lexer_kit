# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Builder::Validator do
  describe "#validate!" do
    it "raises error for undefined mode" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :undefined_mode
      end

      expect { described_class.new(builder).validate! }.to raise_error(LexerKit::BuildError, /undefined mode :undefined_mode/)
    end

    it "suggests similar mode name" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :strng
        mode :string do
          token :CLOSE, "}", pop: true
        end
      end

      expect { described_class.new(builder).validate! }.to raise_error(LexerKit::BuildError) do |error|
        expect(error.message).to include("undefined mode :strng")
        expect(error.diagnostic.notes).to include("did you mean :string?")
      end
    end

    it "allows forward reference to mode" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :inner
        mode :inner do
          token :CLOSE, "}", pop: true
        end
      end

      expect { described_class.new(builder).validate! }.not_to raise_error
    end

    it "does not suggest when no similar mode exists" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :xyz
        mode :string do
          token :CLOSE, "}", pop: true
        end
      end

      expect { described_class.new(builder).validate! }.to raise_error(LexerKit::BuildError) do |error|
        expect(error.message).to include("undefined mode :xyz")
        expect(error.message).not_to include("did you mean")
      end
    end

    it "allows push to default mode" do
      builder = LexerKit.build do
        mode :inner do
          token :CLOSE, "}", push: :default
        end
        token :OPEN, "{", push: :inner
      end

      expect { described_class.new(builder).validate! }.not_to raise_error
    end

    it "rejects a pattern that is neither a String nor a Regexp" do
      expect { LexerKit.build { token :A, nil }.compile }.to raise_error(LexerKit::BuildError, /needs a String or Regexp/)
      expect { LexerKit.build { token :A, :a }.compile }.to raise_error(LexerKit::BuildError, /needs a String or Regexp/)
    end

    it "rejects an empty literal" do
      expect { LexerKit.build { token :E, "" }.compile }.to raise_error(LexerKit::BuildError, /empty pattern/)
    end

    it "rejects a mode without tokens" do
      builder = LexerKit.build do
        token :OPEN, "(", push: :inner
        mode(:inner) { nil }
      end
      expect { builder.compile }.to raise_error(LexerKit::BuildError, /mode :inner defines no tokens/)
    end

    it "rejects other tokens beside a delimited token" do
      builder = LexerKit.build do
        token :A, "a"
        delimited :TEXT, delimiter: "{[" do
          token :CLOSE, "]}", pop: true
        end
      end
      expect { builder.compile }.to raise_error(LexerKit::BuildError, /delimited token/)
    end

    it "rejects :INVALID as a keyword" do
      expect { LexerKit.build { keyword :INVALID, "if" } }.to raise_error(LexerKit::BuildError, /reserved/)
    end

    it "rejects a version outside u32" do
      expect { LexerKit.build { version(-1) && token(:A, "a") }.compile }.to raise_error(LexerKit::BuildError, /version/)
      expect { LexerKit.build { version(2**32) && token(:A, "a") }.compile }.to raise_error(LexerKit::BuildError, /version/)
    end
  end

  describe "the DSL" do
    it "adds to a mode that is defined again, the default mode included" do
      program = LexerKit.build do
        token :A, "a"
        token :OPEN, "(", push: :inner
        mode(:inner) { token :X, "x" }
        mode(:inner) { token :CLOSE, ")", pop: true }
        mode(:default) { token :B, "b" }
      end.compile
      expect(program.tokenize("ab(x)").map(&:name)).to eq([:A, :B, :OPEN, :X, :CLOSE])
    end

    it "takes String names as Symbols" do
      program = LexerKit.build do
        token "OPEN", "(", push: "inner"
        mode("inner") { token "CLOSE", ")", pop: true }
      end.compile
      expect(program.token_names).to include(:OPEN, :CLOSE)
      expect(program.mode_id(:inner)).not_to be_nil
    end

    it "takes a String delimited name as a Symbol, and rejects INVALID there too" do
      program = LexerKit.build do
        delimited "TEXT", delimiter: "{[" do
          token :CLOSE, "]}", pop: true
        end
      end.compile
      expect(program.token_names).to include(:TEXT)
      expect { LexerKit.build { delimited("INVALID", delimiter: "{[") { token :CLOSE, "]}", pop: true } }.compile }
        .to raise_error(LexerKit::BuildError, /reserved/)
    end

    it "reports a name that is not UTF-8 as CompileError" do
      name = "\xFF".b.to_sym
      expect { LexerKit.build { token name, "a" }.compile }.to raise_error(LexerKit::CompileError, /UTF-8/)
    end
  end

  # docs/semantics.ja.md 3.2 and 6.6
  describe "definitions that are errors" do
    # rubocop:disable Style/Semicolon -- one definition a line
    {
      "a scan_until escape unrelated to the close" => [proc { scan_until :C, open: "/*", close: "*/", escape: "xx" }, /escape/],
      "a scan_until escape equal to the close" => [proc { scan_until :C, open: "/*", close: "*/", escape: "*/" }, /escape/],
      "an empty close" => [proc { scan_until :C, open: "/*", close: "" }, /empty `close:`/],
      "an empty open" => [proc { scan_until :C, open: "", close: "*/" }, /open/],
      "an empty delimiter" => [proc { delimited(:T, delimiter: "") { token :A, "a" } }, /empty `delimiter:`/],
      "a delimited escape unrelated to the delimiter" => [proc { delimited(:T, delimiter: "{", escape: "xx") { token :A, "a" } }, /escape/],
      "a delimited without a block" => [proc { delimited :T, delimiter: "{" }, /block/],
      "a keyword given twice in a mode" => [proc { token :A, /a+/; keyword :K, "a"; keyword :L, "a" }, /already a keyword/],
      "a keyword named as a token" => [proc { token :A, /a+/; keyword :A, "a" }, /name of a token/],
      "an empty keyword" => [proc { token :A, /a*/; keyword :K, "" }, /empty/],
      "a keyword no token matches" => [proc { token :A, /a+/; keyword :K, "b" }, /matches no token/],
      "a keyword only a String pattern matches" => [proc { token :A, "a"; keyword :K, "a" }, /matches no token/],
      "a keyword of another mode" => [proc { token :A, /a+/; mode(:m) { token :B, "b"; keyword :K, "a" } }, /matches no token/],
      "a pattern of only the empty string" => [proc { token :E, /()/ }, /only the empty string/],
      "a pattern that matches nothing" => [proc { token :E, /[^\x00-\xff]/n }, /matches nothing/],
      "a token with push and pop" => [proc { token :A, "a", push: :m, pop: true; mode(:m) { token :B, "b" } }, /both/],
      "a mode named as an inner mode" => [proc { delimited(:T, delimiter: "{") { token :A, "a" }; mode(:T_inner) { token :B, "b" } }, /inner mode/],
      "an inner mode already defined" => [proc { mode(:T_inner) { token :B, "b" }; delimited(:T, delimiter: "{") { token :A, "a" } }, /already defined/],
      "tokens of a name with different meta" => [proc { token :A, "a", meta: { x: 1 }; token :A, "b" }, /meta/],
      "a Regexp in EUC-JP" => [proc { token :A, Regexp.new("\u3042".encode("EUC-JP")) }, /EUC-JP/]
    }.each do |what, (definition, message)|
      # rubocop:enable Style/Semicolon
      it "rejects #{what}" do
        expect { LexerKit.build(&definition).compile }.to raise_error(LexerKit::BuildError, message)
      end
    end

    it "takes no `pop:` for delimited" do
      expect { LexerKit.build { delimited(:T, delimiter: "{", pop: true) { token :A, "a" } } }.to raise_error(ArgumentError)
    end

    it "accepts escapes that start or end with the delimiter" do
      expect do
        LexerKit.build do
          scan_until :S, open: "\"", close: "\"", escape: "\\\""
          scan_until :Q, open: "'", close: "'", escape: "''"
        end.compile
      end.not_to raise_error
    end
  end
end
