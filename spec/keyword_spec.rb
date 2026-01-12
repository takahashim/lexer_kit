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
      error :INVALID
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
end

RSpec.describe "Mode Separation" do
  let(:lexer) do
    LexerKit.build do
      token :A, "a", push: :inner
      mode :inner do
        token :B, "b", pop: true
      end
      error :INVALID
    end.compile
  end

  it "tokens does not include mode names" do
    expect(lexer.tokens).to eq([:A, :B, :INVALID])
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
