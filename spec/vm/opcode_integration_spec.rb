# frozen_string_literal: true

require_relative "../../lib/lexer_kit"

# VM Opcode Integration Tests
#
# Tests opcodes that require complex program construction via Builder DSL.
# These are integration tests that verify opcode behavior through actual
# program execution rather than execute_opcode unit tests.
#
# Covered opcodes:
# - PUSH_MODE / POP_MODE: Mode stack operations
# - SWITCH_BYTE: Byte-based dispatch for literal tokens
# - LITERAL_TRIE_COMMIT: Trie best match commit
RSpec.describe "VM Opcode Integration Tests" do
  before do
    skip "native extension required" unless LexerKit.native?
  end

  # Helper to lex input and return tokens
  def lex_tokens(program, input)
    program.load_native!
    tokens = []
    program.lowlevel_each(input) do |tok, start, len|
      tokens << {
        id: tok,
        name: program.token_name(tok),
        text: input.byteslice(start, len)
      }
    end
    tokens
  end

  # ===========================================================================
  # Mode Stack Operations (PUSH_MODE / POP_MODE)
  # ===========================================================================
  describe "Mode Stack Operations (PUSH_MODE/POP_MODE)" do
    it "switches to string mode on quote and back on close quote" do
      program = LexerKit.build do
        mode :default do
          token :WORD, /[a-z]+/
          token :OPEN_QUOTE, /"/, push: :string
        end

        mode :string do
          token :STRING_CONTENT, /[^"]+/
          token :CLOSE_QUOTE, /"/, pop: true
        end

        token :WHITESPACE, /[ \t]+/, skip: true
        error :INVALID
      end.compile

      tokens = lex_tokens(program, 'hello "world" bye')

      expect(tokens.map { |t| t[:name] }).to eq([
        :WORD,           # hello
        :OPEN_QUOTE,     # "
        :STRING_CONTENT, # world
        :CLOSE_QUOTE,    # "
        :WORD            # bye
      ])

      expect(tokens[0][:text]).to eq("hello")
      expect(tokens[2][:text]).to eq("world")
      expect(tokens[4][:text]).to eq("bye")
    end

    it "handles nested mode pushes" do
      program = LexerKit.build do
        mode :default do
          token :OPEN_PAREN, /\(/, push: :paren
          token :WORD, /[a-z]+/
        end

        mode :paren do
          token :OPEN_BRACKET, /\[/, push: :bracket
          token :CLOSE_PAREN, /\)/, pop: true
          token :WORD, /[a-z]+/
        end

        mode :bracket do
          token :CLOSE_BRACKET, /\]/, pop: true
          token :WORD, /[a-z]+/
        end

        error :INVALID
      end.compile

      # Use input without spaces to avoid mode-specific whitespace handling
      tokens = lex_tokens(program, "a(b[c]d)e")

      expect(tokens.map { |t| t[:name] }).to eq([
        :WORD,           # a
        :OPEN_PAREN,     # (
        :WORD,           # b
        :OPEN_BRACKET,   # [
        :WORD,           # c
        :CLOSE_BRACKET,  # ]
        :WORD,           # d
        :CLOSE_PAREN,    # )
        :WORD            # e
      ])
    end

    it "restores previous mode on pop" do
      program = LexerKit.build do
        mode :default do
          token :NUMBER, /[0-9]+/
          token :OPEN_QUOTE, /"/, push: :string
        end

        mode :string do
          token :WORD, /[a-z]+/
          token :CLOSE_QUOTE, /"/, pop: true
        end

        error :INVALID
      end.compile

      tokens = lex_tokens(program, '123"hello"456')

      expect(tokens.map { |t| t[:name] }).to eq([
        :NUMBER,       # 123 (in default mode)
        :OPEN_QUOTE,   # "
        :WORD,         # hello (in string mode)
        :CLOSE_QUOTE,  # "
        :NUMBER        # 456 (back to default mode)
      ])
    end

    it "handles multiple mode switches in sequence" do
      program = LexerKit.build do
        mode :default do
          token :OPEN_A, /a/, push: :mode_a
          token :OPEN_B, /b/, push: :mode_b
          token :WORD, /[x-z]+/
        end

        mode :mode_a do
          token :CONTENT_A, /[0-9]+/
          token :CLOSE_A, /A/, pop: true
        end

        mode :mode_b do
          token :CONTENT_B, /[0-9]+/
          token :CLOSE_B, /B/, pop: true
        end

        error :INVALID
      end.compile

      tokens = lex_tokens(program, "a123Ab456Bxyz")

      expect(tokens.map { |t| t[:name] }).to eq([
        :OPEN_A,     # a
        :CONTENT_A,  # 123
        :CLOSE_A,    # A (pop to default)
        :OPEN_B,     # b
        :CONTENT_B,  # 456
        :CLOSE_B,    # B (pop to default)
        :WORD        # xyz
      ])
    end
  end

  # ===========================================================================
  # Switch Byte Operations (SWITCH_BYTE)
  # ===========================================================================
  describe "Switch Byte Operations (SWITCH_BYTE)" do
    it "dispatches literal tokens based on first byte" do
      program = LexerKit.build do
        token :IF, "if"
        token :ELSE, "else"
        token :WHILE, "while"
        token :IDENTIFIER, /[a-z]+/
        token :WHITESPACE, /[ \t]+/, skip: true
        error :INVALID
      end.compile

      tokens = lex_tokens(program, "if else while foo")

      expect(tokens.map { |t| t[:name] }).to eq([
        :IF,
        :ELSE,
        :WHILE,
        :IDENTIFIER
      ])

      expect(tokens.map { |t| t[:text] }).to eq(%w[if else while foo])
    end

    it "handles longest match correctly with literals" do
      program = LexerKit.build do
        token :IF, "if"
        token :IFFY, "iffy"
        token :IDENTIFIER, /[a-z]+/
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      tokens = lex_tokens(program, "if iffy identifier")

      expect(tokens.map { |t| t[:name] }).to eq([
        :IF,
        :IFFY,
        :IDENTIFIER
      ])

      expect(tokens[0][:text]).to eq("if")
      expect(tokens[1][:text]).to eq("iffy")
    end

    it "uses SWITCH_BYTE for multiple literals starting with same byte" do
      program = LexerKit.build do
        token :INT, "int"
        token :IF, "if"
        token :IN, "in"
        token :IDENTIFIER, /[a-z]+/
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      # Verify SWITCH_BYTE is generated
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::SWITCH_BYTE)

      tokens = lex_tokens(program, "int if in foo")

      expect(tokens.map { |t| t[:name] }).to eq([
        :INT,
        :IF,
        :IN,
        :IDENTIFIER
      ])
    end

    it "handles mixed literal and regex tokens" do
      program = LexerKit.build do
        token :FUNCTION, "function"
        token :FOR, "for"
        token :NUMBER, /[0-9]+/
        token :IDENTIFIER, /[a-z]+/
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      tokens = lex_tokens(program, "function for 123 foo")

      expect(tokens.map { |t| t[:name] }).to eq([
        :FUNCTION,
        :FOR,
        :NUMBER,
        :IDENTIFIER
      ])
    end
  end

  # ===========================================================================
  # Literal Trie Commit (LITERAL_TRIE_COMMIT)
  # ===========================================================================
  describe "Literal Trie Commit (LITERAL_TRIE_COMMIT)" do
    it "commits best match from literal trie" do
      program = LexerKit.build do
        # Literal tokens only (no regex) to trigger LITERAL_TRIE_COMMIT
        token :IF, "if"
        token :IN, "in"
        token :ELSE, "else"
        token :ELSEIF, "elseif"
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      # Verify LITERAL_TRIE_COMMIT is generated
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::LITERAL_TRIE_COMMIT)

      # Test behavior
      tokens = lex_tokens(program, "if in else elseif")
      expect(tokens.map { |t| t[:name] }).to eq([:IF, :IN, :ELSE, :ELSEIF])
    end

    it "prefers longest literal match" do
      program = LexerKit.build do
        token :NEW, "new"
        token :NEWLINE, "newline"
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      # Verify LITERAL_TRIE_COMMIT is generated
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::LITERAL_TRIE_COMMIT)

      tokens = lex_tokens(program, "new newline")

      expect(tokens.map { |t| t[:name] }).to eq([
        :NEW,
        :NEWLINE
      ])

      expect(tokens[0][:text]).to eq("new")
      expect(tokens[1][:text]).to eq("newline")
    end

    it "handles multiple literal matches correctly" do
      program = LexerKit.build do
        token :CLASS, "class"
        token :CONST, "const"
        token :CONSTRUCTOR, "constructor"
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      # Verify LITERAL_TRIE_COMMIT is generated
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::LITERAL_TRIE_COMMIT)

      tokens = lex_tokens(program, "class const constructor")

      expect(tokens.map { |t| t[:name] }).to eq([
        :CLASS,
        :CONST,
        :CONSTRUCTOR
      ])
    end

    it "respects token definition order for same-length literals" do
      program = LexerKit.build do
        token :OR, "or"
        token :OF, "of"
        token :ON, "on"
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      # Verify LITERAL_TRIE_COMMIT is generated
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::LITERAL_TRIE_COMMIT)

      tokens = lex_tokens(program, "or of on")

      expect(tokens.map { |t| t[:name] }).to eq([
        :OR,
        :OF,
        :ON
      ])
    end

    it "jumps to fail_target when no literal matches" do
      program = LexerKit.build do
        # Use literals with same first byte to trigger LITERAL_TRIE_COMMIT
        token :IF, "if"
        token :IN, "in"
        token :INT, "int"
        token :WHITESPACE, / +/, skip: true
        error :INVALID # fail_target jumps to this error handling
      end.compile

      # Verify LITERAL_TRIE_COMMIT is generated
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::LITERAL_TRIE_COMMIT)

      # Test with input that doesn't match any literal
      tokens = lex_tokens(program, "if xyz in")

      expect(tokens.map { |t| t[:name] }).to eq([
        :IF,
        :INVALID,  # "x" - no match, jumped to fail_target (error handling)
        :INVALID,  # "y"
        :INVALID,  # "z"
        :IN
      ])

      expect(tokens[0][:text]).to eq("if")
      expect(tokens[1][:text]).to eq("x")
      expect(tokens[2][:text]).to eq("y")
      expect(tokens[3][:text]).to eq("z")
      expect(tokens[4][:text]).to eq("in")
    end
  end

  # ===========================================================================
  # Combined Operations Test
  # ===========================================================================
  describe "Combined Opcode Operations" do
    it "uses all opcode types in realistic lexer" do
      program = LexerKit.build do
        mode :default do
          # Literals (SWITCH_BYTE / LITERAL_TRIE_COMMIT)
          token :IF, "if"
          token :ELSE, "else"
          token :WHILE, "while"

          # Regex (DFA_RUN_IF_MATCH)
          token :NUMBER, /[0-9]+/
          token :IDENTIFIER, /[a-z]+/

          # Mode switch (PUSH_MODE)
          token :OPEN_STRING, /"/, push: :string

          token :WHITESPACE, /[ \t\n]+/, skip: true
        end

        mode :string do
          # Inside string mode (SCAN_UNTIL_ESCAPE)
          token :STRING_CONTENT, /[^"]+/
          token :CLOSE_STRING, /"/, pop: true
        end

        error :INVALID
      end.compile

      input = 'if x 123 "hello" else'
      tokens = lex_tokens(program, input)

      expect(tokens.map { |t| t[:name] }).to eq([
        :IF,
        :IDENTIFIER,    # x
        :NUMBER,        # 123
        :OPEN_STRING,   # "
        :STRING_CONTENT, # hello
        :CLOSE_STRING, # "
        :ELSE
      ])

      # Verify opcodes are present
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode).uniq

      # Should use multiple opcode types
      expect(opcodes).to include(LexerKit::IR::Opcode::PUSH_MODE)
      expect(opcodes).to include(LexerKit::IR::Opcode::POP_MODE)
      # Either SWITCH_BYTE or LITERAL_TRIE_COMMIT for literals
      has_literal_opcodes = opcodes.include?(LexerKit::IR::Opcode::SWITCH_BYTE) ||
                            opcodes.include?(LexerKit::IR::Opcode::LITERAL_TRIE_COMMIT)
      expect(has_literal_opcodes).to be(true)
    end

    it "handles best match selection with overlapping patterns (COMMIT_BEST)" do
      program = LexerKit.build do
        # Overlapping literal patterns
        token :IF, "if"
        token :IFFY, "iffy"
        token :IN, "in"
        token :IDENTIFIER, /[a-z]+/
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      tokens = lex_tokens(program, "if iffy ifoo in")

      expect(tokens.map { |t| t[:name] }).to eq([
        :IF,         # "if" - exact match (2 chars)
        :IFFY,       # "iffy" - longest match (4 chars, not IF)
        :IDENTIFIER, # "ifoo" - no literal match, falls back to regex
        :IN          # "in" - exact match (2 chars)
      ])

      expect(tokens[0][:text]).to eq("if")
      expect(tokens[1][:text]).to eq("iffy")
      expect(tokens[2][:text]).to eq("ifoo")
      expect(tokens[3][:text]).to eq("in")

      # Verify COMMIT_BEST is used for best match selection
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::COMMIT_BEST)
    end

    it "generates error tokens for invalid input (EMIT_ERROR)" do
      program = LexerKit.build do
        token :NUMBER, /[0-9]+/
        token :WORD, /[a-z]+/
        token :WHITESPACE, / +/, skip: true
        error :INVALID
      end.compile

      # Input with invalid characters: !@#
      # Note: Each invalid character generates a separate error token
      tokens = lex_tokens(program, "123 abc !@# xyz")

      expect(tokens.map { |t| t[:name] }).to eq([
        :NUMBER,   # 123
        :WORD,     # abc
        :INVALID,  # !
        :INVALID,  # @
        :INVALID,  # #
        :WORD      # xyz
      ])

      expect(tokens[0][:text]).to eq("123")
      expect(tokens[1][:text]).to eq("abc")
      expect(tokens[2][:text]).to eq("!")
      expect(tokens[3][:text]).to eq("@")
      expect(tokens[4][:text]).to eq("#")
      expect(tokens[5][:text]).to eq("xyz")

      # Verify error tokens have correct spans
      expect(tokens[2][:id]).to be > 0  # error token ID
      expect(tokens[3][:id]).to be > 0  # error token ID
      expect(tokens[4][:id]).to be > 0  # error token ID

      # Verify EMIT_ERROR is used
      instructions = program.instance_variable_get(:@instructions)
      opcodes = instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT_ERROR)
    end
  end
end
