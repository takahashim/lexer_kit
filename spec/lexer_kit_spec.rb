# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit do
  describe "Core::Source" do
    it "holds bytes and filename" do
      src = LexerKit::Core::Source.new("hello\nworld", filename: "test.txt")
      expect(src.bytes).to eq("hello\nworld".b)
      expect(src.filename).to eq("test.txt")
      expect(src.length).to eq(11)
    end

    it "converts byte offset to line/column" do
      src = LexerKit::Core::Source.new("hello\nworld\nfoo")
      expect(src.line_col(0)).to eq([1, 1])
      expect(src.line_col(5)).to eq([1, 6])
      expect(src.line_col(6)).to eq([2, 1])
      expect(src.line_col(12)).to eq([3, 1])
    end

    it "retrieves line content" do
      src = LexerKit::Core::Source.new("hello\nworld\nfoo")
      expect(src.line_slice(1)).to eq("hello")
      expect(src.line_slice(2)).to eq("world")
      expect(src.line_slice(3)).to eq("foo")
    end

    it "gives line content and span text in the input's encoding, as Token#text" do
      src = LexerKit::Core::Source.new("ab あい\ncd")
      expect(src.line_slice(1)).to eq("ab あい")
      expect(src.text(LexerKit::Core::Span.new(3, 3))).to eq("あ")
      sjis = LexerKit::Core::Source.new("あ\nい".encode("Shift_JIS"))
      expect(sjis.line_slice(2)).to eq("い".encode("Shift_JIS"))
    end

    it "places the caret of a diagnostic by characters" do
      src = LexerKit::Core::Source.new("ab あい @@ cd")
      token = LexerKit::Core::Token.new(id: 1, name: :INVALID, start: 10, len: 2, source: src)
      expect(token.render_diagnostic("bad", color: false).lines.last).to eq("   |       ^~")
    end

    it "does not freeze the caller's String" do
      input = +"a b"
      LexerKit::Core::Source.new(input)
      expect(input).not_to be_frozen
    end

    it "is not changed by a later change to the caller's String" do
      input = +"héllo"
      src = LexerKit::Core::Source.new(input)
      input.replace("x")
      expect(src.byte_offset_for_char_index(2)).to eq(3)
    end
  end

  describe "Core::Span" do
    it "represents a byte range" do
      span = LexerKit::Core::Span.new(5, 10)
      expect(span.start).to eq(5)
      expect(span.len).to eq(10)
      expect(span.end).to eq(15)
    end

    it "slices bytes" do
      span = LexerKit::Core::Span.new(6, 5)
      expect(span.slice("hello world!".b)).to eq("world")
    end
  end

  describe "Core::Diagnostic" do
    it "renders error with context" do
      src = LexerKit::Core::Source.new("hello\nworld\n", filename: "test.txt")
      diag = LexerKit::Core::Diagnostic.new(
        level: :error,
        message: "unexpected character",
        span: LexerKit::Core::Span.new(6, 3)
      )
      output = diag.render(src, color: false)
      expect(output).to include("test.txt:2:1")
      expect(output).to include("error:")
      expect(output).to include("unexpected character")
      expect(output).to include("world")
      expect(output).to include("^~~")
    end

    it "shows a line in another encoding as UTF-8 beside a non-ASCII message" do
      span = LexerKit::Core::Span.new(0, 2)
      diag = LexerKit::Core::Diagnostic.new(level: :error, message: "不正", span: span)
      ["あい\n".encode("Shift_JIS"), "あい\n".b].each do |input|
        expect(diag.render(LexerKit::Core::Source.new(input), color: false).lines[1]).to eq(" 1 | あい\n")
      end
      invalid = LexerKit::Core::Source.new("あい\xFF @@")
      bad = LexerKit::Core::Diagnostic.new(level: :error, message: "bad", span: LexerKit::Core::Span.new(8, 2))
      output = bad.render(invalid, color: false)
      expect(output).to be_valid_encoding
      expect(output.lines.last).to eq("   |     ^~")
      utf16 = LexerKit::Core::Source.new("ab".encode("UTF-16LE"))
      expect(diag.render(utf16, color: false)).to include(" 1 | ab")
    end
  end

  describe "Builder DSL" do
    it "defines tokens" do
      builder = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
        token :IDENT, /[a-z]+/
      end

      expect(builder.token_defs.size).to eq(3)
      expect(builder.token_defs[0].name).to eq(:LBRACE)
      expect(builder.token_defs[1].name).to eq(:RBRACE)
      expect(builder.token_defs[2].name).to eq(:IDENT)
      expect(builder.error_token).to eq(:INVALID)
    end

    it "compiles to IR" do
      builder = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
      end

      compiled = builder.compile
      expect(compiled).to be_a(LexerKit::IR::CompiledProgram)
      # User tokens start at FIRST_USER_TOKEN_ID (8)
      expect(compiled.token_id(:LBRACE)).to eq(LexerKit::FIRST_USER_TOKEN_ID)
      expect(compiled.token_id(:RBRACE)).to eq(LexerKit::FIRST_USER_TOKEN_ID + 1)
      expect(compiled.token_name(LexerKit::FIRST_USER_TOKEN_ID)).to eq(:LBRACE)
    end
  end

  describe "IR::Instruction" do
    it "serializes and deserializes" do
      instr = LexerKit::IR::Instruction.new(LexerKit::IR::Opcode::EMIT, 42)
      binary = instr.to_binary
      restored = LexerKit::IR::Instruction.from_binary(binary)
      expect(restored.opcode).to eq(instr.opcode)
      expect(restored.arg).to eq(instr.arg)
    end
  end

  describe "IR::CompiledProgram" do
    it "serializes and deserializes" do
      builder = LexerKit.build do
        token :A, "a"
        token :B, "b"
      end

      compiled = builder.compile
      binary = compiled.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      expect(restored.token_names).to eq(compiled.token_names)
      expect(restored.instructions.size).to eq(compiled.instructions.size)
    end
  end

  describe "Core::Token" do
    let(:source) { LexerKit::Core::Source.new("hello\nworld\n", filename: "test.txt") }

    it "holds token information" do
      token = LexerKit::Core::Token.new(
        id: 1,
        name: :WORD,
        start: 0,
        len: 5,
        source: source
      )
      expect(token.id).to eq(1)
      expect(token.name).to eq(:WORD)
      expect(token.start).to eq(0)
      expect(token.len).to eq(5)
      expect(token.text).to eq("hello")
    end

    it "computes line and column lazily" do
      token = LexerKit::Core::Token.new(
        id: 1,
        name: :WORD,
        start: 6,
        len: 5,
        source: source
      )
      expect(token.line).to eq(2)
      expect(token.col).to eq(1)
      expect(token.text).to eq("world")
    end

    it "provides span object" do
      token = LexerKit::Core::Token.new(
        id: 1,
        name: :WORD,
        start: 6,
        len: 5,
        source: source
      )
      expect(token.span).to be_a(LexerKit::Core::Span)
      expect(token.span.start).to eq(6)
      expect(token.span.len).to eq(5)
    end

    it "detects error tokens" do
      # Error tokens have id == INVALID_TOKEN_ID (1)
      token = LexerKit::Core::Token.new(
        id: LexerKit::INVALID_TOKEN_ID,
        name: :INVALID,
        start: 0,
        len: 1,
        source: source
      )
      expect(token.error?).to be true

      # Normal tokens have id != INVALID_TOKEN_ID
      normal_token = LexerKit::Core::Token.new(
        id: LexerKit::FIRST_USER_TOKEN_ID,
        name: :WORD,
        start: 0,
        len: 5,
        source: source
      )
      expect(normal_token.error?).to be false
    end

    it "creates diagnostic from token" do
      token = LexerKit::Core::Token.new(
        id: 99,
        name: :INVALID,
        start: 6,
        len: 1,
        source: source
      )
      diag = token.to_diagnostic("unexpected character")
      expect(diag).to be_a(LexerKit::Core::Diagnostic)
      expect(diag.message).to eq("unexpected character")
      expect(diag.span.start).to eq(6)
    end

    it "renders diagnostic with source context" do
      token = LexerKit::Core::Token.new(
        id: 99,
        name: :INVALID,
        start: 6,
        len: 1,
        source: source
      )
      output = token.render_diagnostic("unexpected character", color: false)
      expect(output).to include("test.txt:2:1")
      expect(output).to include("unexpected character")
    end
  end

  describe "on-demand token API" do
    let(:lexer) do
      LexerKit.build do
        token :WORD, /[a-z]+/
        token :NUMBER, /[0-9]+/
        token :WS, /\s+/, skip: true
      end.compile
    end

    describe "#error_token?" do
      it "returns true for error tokens" do
        error_id = lexer.token_id(:INVALID)
        expect(lexer.error_token?(error_id)).to be true
      end

      it "returns false for non-error tokens" do
        word_id = lexer.token_id(:WORD)
        expect(lexer.error_token?(word_id)).to be false
      end
    end

    describe "#make_token" do
      it "creates a Token object" do
        input = "hello"
        lexer.lowlevel_each(input) do |tok, start, len|
          token = lexer.make_token(tok, start, len, input: input)
          expect(token).to be_a(LexerKit::Core::Token)
          expect(token.name).to eq(:WORD)
          expect(token.text).to eq("hello")
        end
      end

      it "provides line and column info" do
        input = "hello\nworld"
        tokens = []
        lexer.lowlevel_each(input) do |tok, start, len|
          tokens << lexer.make_token(tok, start, len, input: input)
        end

        expect(tokens[0].line).to eq(1)
        expect(tokens[0].col).to eq(1)
        expect(tokens[1].line).to eq(2)
        expect(tokens[1].col).to eq(1)
      end

      it "accepts filename for diagnostics" do
        input = "hello @world"
        lexer.lowlevel_each(input) do |tok, start, len|
          if lexer.error_token?(tok)
            token = lexer.make_token(tok, start, len, input: input, filename: "test.txt")
            output = token.render_diagnostic("unexpected", color: false)
            expect(output).to include("test.txt")
            expect(output).to include("unexpected")
          end
        end
      end

      it "detects error tokens via error?" do
        input = "hello @world"
        error_tokens = []
        lexer.lowlevel_each(input) do |tok, start, len|
          if lexer.error_token?(tok)
            error_tokens << lexer.make_token(tok, start, len, input: input)
          end
        end

        expect(error_tokens.size).to eq(1)
        expect(error_tokens[0].error?).to be true
        expect(error_tokens[0].text).to eq("@")
      end
    end

    describe "zero overhead for normal case" do
      it "does not create Source when no errors" do
        input = "hello world"
        source_created = false

        # Monkey-patch to detect Source creation
        original_new = LexerKit::Core::Source.method(:new)
        allow(LexerKit::Core::Source).to receive(:new) do |*args, **kwargs|
          source_created = true
          original_new.call(*args, **kwargs)
        end

        lexer.lowlevel_each(input) do |tok, start, len|
          # Don't call make_token - normal case
        end

        expect(source_created).to be false
      end
    end
  end
end
