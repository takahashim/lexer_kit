# frozen_string_literal: true

require "spec_helper"

# docs/semantics.ja.md 4.1, 4.4 and 5
RSpec.describe "scan_until and the state at the end of the input" do
  before { skip "Native extension not available" unless LexerKit.native? }

  def lex(program, input)
    stream = program.stream(input)
    tokens = []
    until stream.eof?
      tokens << [stream.token_name, stream.text]
      stream.advance
    end
    [tokens, stream.end_modes, stream.unclosed]
  end

  let(:program) do
    LexerKit.build do
      token :OP, %r{[*/]+}
      scan_until :COMMENT, open: "/*", close: "*/"
      scan_until :STRING, open: '"', close: '"', escape: '\\"'
      scan_until :QUOTED, open: "'", close: "'", escape: "''"
      token :WORD, /[a-z]+/
      token :SPACE, " ", skip: true
    end.compile
  end

  it "gives a token from the open delimiter through the close" do
    expect(lex(program, "a /* b */ c").first).to eq([[:WORD, "a"], [:COMMENT, "/* b */"], [:WORD, "c"]])
  end

  it "gives a token for empty contents" do
    expect(lex(program, '""').first).to eq([[:STRING, '""']])
  end

  it "competes with the length of the whole token" do
    expect(lex(program, "/**/").first).to eq([[:OP, "/**/"]])
    expect(lex(program, "/*a*/").first).to eq([[:COMMENT, "/*a*/"]])
  end

  it "skips an escape that ends with the close, but not one before the contents" do
    expect(lex(program, '"a\\"b" c').first).to eq([[:STRING, '"a\\"b"'], [:WORD, "c"]])
    expect(lex(program, '"\\"').first).to eq([[:STRING, '"\\"']])
  end

  it "skips an escape that starts with the close" do
    expect(lex(program, "'it''s' a").first).to eq([[:QUOTED, "'it''s'"], [:WORD, "a"]])
  end

  it "reports a scan_until the input ends inside" do
    expect(lex(program, "a /* b")).to eq([[[:WORD, "a"], [:COMMENT, "/* b"]], [], :COMMENT])
    expect(lex(program, '"\\"')[2]).to eq(:STRING)
    expect(lex(program, "/* b */")[2]).to be_nil
  end

  it "reports an unclosed scan_until that is skipped" do
    skipped = LexerKit.build { scan_until :COMMENT, open: "#", close: "\n", skip: true }.compile
    expect(lex(skipped, "# a")).to eq([[], [], :COMMENT])
  end

  it "disassembles its instructions" do
    require "lexer_kit/debug"
    lines = LexerKit::Debug::Disassembler.new(program).disassemble.lines.grep(/SCAN_UNTIL/)
    expect(lines).to include(/SCAN_UNTIL_MATCH +const=\d+$/, /SCAN_UNTIL_UNCLOSED +token=COMMENT const=\d+$/)
  end

  it "makes no token or mode of its own" do
    expect(program.token_names).to eq([*program.token_names.first(8), :OP, :COMMENT, :STRING, :QUOTED, :WORD, :SPACE])
    expect(program.mode_names).to eq([:default])
  end

  it "reports the modes still open at the end" do
    nested = LexerKit.build do
      token :OPEN, "(", push: :paren
      mode :paren do
        token :OPEN, "(", push: :paren
        token :CLOSE, ")", pop: true
        token :QUOTE, "'", push: :template
      end
      mode :template do
        delimited :TEXT, delimiter: "{" do
          token :CLOSE, "}", pop: true
        end
      end
    end.compile
    expect(lex(nested, "((")[1]).to eq(%i[paren paren])
    expect(lex(nested, "(()")[1]).to eq(%i[paren])
    expect(lex(nested, "(())")[1]).to eq([])
    expect(lex(nested, "('a{")[1]).to eq(%i[paren template TEXT_inner])
  end
end
