# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../lib/lexer_kit"

RSpec.describe "text block lexing" do
  before do
    skip "native extension required" unless LexerKit.native?
  end

  def build_lexer(
    open: "|||",
    close: "|||",
    escape: nil,
    indent: :same_or_less
  )
    LexerKit.build do
      text_block :TEXT,
                 open: open,
                 close: close,
                 indent: indent,
                 escape: escape
      token :WHITESPACE, /[ \t\r\n]+/, skip: true
      error :INVALID
    end.compile
  end

  def lex_text(lexer, input)
    lexer.load_native!
    tokens = []
    lexer.lowlevel_each(input) do |tok, start, len|
      tokens << { name: lexer.token_name(tok), text: input.byteslice(start, len) }
    end
    tokens
  end

  it "lexes a basic text block" do
    lexer = build_lexer
    input = "|||\n  hello\n|||"
    tokens = lex_text(lexer, input)
    expect(tokens.map { |t| t[:name] }).to eq([:TEXT])
    expect(tokens[0][:text]).to eq("\n  hello\n")
  end

  it "allows closing at shallower indentation" do
    lexer = build_lexer
    input = "  |||\ncontent\n|||\n"
    tokens = lex_text(lexer, input)
    expect(tokens[0][:text]).to eq("\ncontent\n")
  end

  it "treats escape as content" do
    lexer = build_lexer(escape: "||||")
    input = "|||\n  ||||\n|||"
    tokens = lex_text(lexer, input)
    expect(tokens[0][:text]).to eq("\n  ||||\n")
  end

  it "ignores close delimiters that are too indented" do
    lexer = build_lexer
    input = "  |||\n    line\n    |||\n  done\n  |||\n"
    tokens = lex_text(lexer, input)
    expect(tokens[0][:text]).to include("    |||\n")
    expect(tokens[0][:text]).to end_with("  done\n")
  end

  it "stops at EOF without a closing delimiter" do
    lexer = build_lexer
    input = "|||\nno end"
    tokens = lex_text(lexer, input)
    expect(tokens[0][:text]).to eq("\nno end")
  end

  describe "indent: :none (HEREDOC style)" do
    it "closes at any indentation at BOL" do
      lexer = build_lexer(open: "<<EOF", close: "EOF", indent: :none)
      input = "<<EOF\n  hello\n    EOF\nafter"
      tokens = lex_text(lexer, input)
      # With indent: :none, "    EOF" at BOL (any indent) should close
      expect(tokens[0][:text]).to eq("\n  hello\n")
    end

    it "allows deeply indented close with indent: :none" do
      lexer = build_lexer(open: "<<<", close: ">>>", indent: :none)
      input = "<<<\ncontent\n        >>>\n"
      tokens = lex_text(lexer, input)
      expect(tokens[0][:text]).to eq("\ncontent\n")
    end
  end

  describe "tab handling" do
    it "fails when tab is used in open delimiter line indentation" do
      lexer = build_lexer
      # Tab before the opening ||| - should cause parsing failure
      input = "\t|||\ncontent\n|||"
      tokens = lex_text(lexer, input)
      # Lexer should not produce a valid complete TEXT token with the expected content
      # (it may emit empty TEXT or INVALID tokens)
      text_tokens = tokens.select { |t| t[:name] == :TEXT && !t[:text].empty? }
      expect(text_tokens).to be_empty.or(satisfy { |t| t.none? { |tok| tok[:text] == "\ncontent\n" } })
    end

    it "fails when tab is used in close candidate line indentation" do
      lexer = build_lexer
      # Tab before the closing ||| candidate - should cause parsing failure
      input = "|||\ncontent\n\t|||"
      tokens = lex_text(lexer, input)
      # Lexer should not produce a valid complete TEXT token with the expected content
      text_tokens = tokens.select { |t| t[:name] == :TEXT && !t[:text].empty? }
      expect(text_tokens).to be_empty.or(satisfy { |t| t.none? { |tok| tok[:text] == "\ncontent\n" } })
    end

    it "allows tab in content (not in indentation)" do
      lexer = build_lexer
      # Tab in content is OK
      input = "|||\nhello\tworld\n|||"
      tokens = lex_text(lexer, input)
      expect(tokens[0][:text]).to eq("\nhello\tworld\n")
    end
  end
end
