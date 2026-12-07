# frozen_string_literal: true

require "lexer_kit"

RSpec.describe "Keyword Support" do
  let(:lexer) do
    LexerKit.build do
      token :WS, /\s+/, skip: true
      token :IDENT, /[a-z][a-z0-9]*/
      keyword :IF, "if"
      keyword :ELSE, "else"
      keyword :WHILE, "while"
    end.compile
  end

  def tokenize(input)
    tokens = []
    lexer.lowlevel_each(input) do |tok, start, len|
      tokens << [lexer.token_name(tok), input.byteslice(start, len)]
    end
    tokens
  end

  it "recognizes keywords" do
    tokens = tokenize("if x else y while z")
    expect(tokens.map(&:first)).to eq([:IF, :IDENT, :ELSE, :IDENT, :WHILE, :IDENT])
  end

  it "does not match partial keywords" do
    tokens = tokenize("iffy elsewhere whilest")
    expect(tokens.map(&:first)).to eq([:IDENT, :IDENT, :IDENT])
  end

  it "handles keyword at end of input" do
    tokens = tokenize("foo if")
    expect(tokens.map(&:first)).to eq([:IDENT, :IF])
  end

  it "handles consecutive keywords" do
    tokens = tokenize("if else while")
    expect(tokens.map(&:first)).to eq([:IF, :ELSE, :WHILE])
  end

  it "includes keywords in token_names" do
    expect(lexer.tokens).to include(:IF, :ELSE, :WHILE, :IDENT)
  end

  # docs/semantics.ja.md 4.3: a keyword belongs to the mode it is written in.
  it "renames tokens only in the keyword's mode" do
    program = LexerKit.build do
      token :IDENT, /[a-z]+/
      token :OPEN, "<", push: :tag
      keyword :IF, "if"
      mode :tag do
        token :NAME, /[a-z]+/
        token :CLOSE, ">", pop: true
        keyword :DIV, "div"
      end
    end.compile
    expect(program.tokenize("if<if>div<div>").map(&:name)).to eq(%i[IF OPEN NAME CLOSE IDENT OPEN DIV CLOSE])
  end
end

RSpec.describe "Mode Separation" do
  let(:lexer) do
    LexerKit.build do
      token :A, "a", push: :inner
      mode :inner do
        token :B, "b", pop: true
      end
    end.compile
  end

  it "tokens does not include mode names" do
    # :INVALID is reserved at ID 1, user tokens start at ID 8
    expect(lexer.tokens).to eq([:INVALID, :A, :B])
    expect(lexer.tokens).not_to include(:default)
    expect(lexer.tokens).not_to include(:inner)
  end

  it "modes returns mode names" do
    expect(lexer.modes).to include(:default, :inner)
  end

  it "mode_id returns correct id" do
    expect(lexer.mode_id(:default)).to eq(0)
    expect(lexer.mode_id(:inner)).to eq(1)
  end
end
