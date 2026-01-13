# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Builder::Compiler do
  describe "token compilation" do
    it "generates correct token_names order" do
      compiled = LexerKit.build do
        token :A, "a"
        token :B, "b"
        token :C, /c+/
        error :INVALID
      end.compile

      expect(compiled.tokens).to eq([:A, :B, :C, :INVALID])
    end

    it "generates KEYWORD_LOOKUP instruction for regex with keywords" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::KEYWORD_LOOKUP)
    end

    it "does not generate KEYWORD_LOOKUP when no keywords defined" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :NUMBER, /[0-9]+/
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).not_to include(LexerKit::IR::Opcode::KEYWORD_LOOKUP)
    end

    it "includes keywords in token_names" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
        error :INVALID
      end.compile

      expect(compiled.tokens).to include(:IF, :ELSE)
    end

    it "separates mode_names from token_names" do
      compiled = LexerKit.build do
        token :A, "a", push: :inner
        mode :inner do
          token :B, "b", pop: true
        end
        error :INVALID
      end.compile

      expect(compiled.tokens).to eq([:A, :B, :INVALID])
      expect(compiled.tokens).not_to include(:default)
      expect(compiled.tokens).not_to include(:inner)
      expect(compiled.modes).to include(:default, :inner)
    end

    it "generates correct mode offsets" do
      compiled = LexerKit.build do
        token :A, "a", push: :inner
        mode :inner do
          token :B, "b", pop: true
        end
        error :INVALID
      end.compile

      default_offset = compiled.mode_offset(:default)
      inner_offset = compiled.mode_offset(:inner)

      expect(default_offset).to be_a(Integer)
      expect(inner_offset).to be_a(Integer)
      expect(default_offset).not_to eq(inner_offset)
    end

    it "generates DFA_RUN_IF_MATCH for single-candidate regex token" do
      # When there's only one regex candidate starting with a given byte,
      # the compiler uses the optimized DFA_RUN_IF_MATCH opcode
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::DFA_RUN_IF_MATCH)
      # DFA_RUN_IF_MATCH must be followed by JUMP_IF_FAIL
      dfa_run_if_match_indices = compiled.instructions.each_index.select do |i|
        compiled.instructions[i].opcode == LexerKit::IR::Opcode::DFA_RUN_IF_MATCH
      end
      dfa_run_if_match_indices.each do |i|
        next_instr = compiled.instructions[i + 1]
        expect(next_instr&.opcode).to eq(LexerKit::IR::Opcode::JUMP_IF_FAIL)
      end
    end

    it "generates DFA_RUN for multiple-candidate regex tokens" do
      # When multiple regex tokens can match the same starting byte,
      # the compiler uses DFA_RUN with UPDATE_BEST for longest-match semantics
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :KEYWORD_IF, /if/
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      # Multiple candidates use DFA_RUN (not DFA_RUN_IF_MATCH) with best-match tracking
      expect(opcodes).to include(LexerKit::IR::Opcode::DFA_RUN)
      expect(opcodes).to include(LexerKit::IR::Opcode::CLEAR_BEST)
      expect(opcodes).to include(LexerKit::IR::Opcode::UPDATE_BEST)
    end

    it "generates SWITCH_BYTE for literal tokens" do
      compiled = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::SWITCH_BYTE)
    end

    it "generates EMIT for non-skip tokens" do
      compiled = LexerKit.build do
        token :A, "a"
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT)
    end

    it "generates EMIT_SKIP for skip tokens" do
      compiled = LexerKit.build do
        token :WS, /\s+/, skip: true
        token :A, "a"
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT_SKIP)
    end
  end

  describe "delimited compilation" do
    it "generates SCAN_UNTIL instruction" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[" do
          token :IDENT, /[a-z]+/
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::SCAN_UNTIL)
    end

    it "creates inner mode for block syntax" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[" do
          token :IDENT, /[a-z]+/
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      expect(compiled.modes).to include(:TEXT_inner)
    end

    it "stores delimiter in constant pool" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[" do
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      # Constant pool should contain the delimiter
      expect(compiled.constant_pool.size).to be >= 1
    end

    it "generates SCAN_UNTIL_ESCAPE instruction with escape option" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::SCAN_UNTIL_ESCAPE)
      expect(opcodes).not_to include(LexerKit::IR::Opcode::SCAN_UNTIL)
    end

    it "tokenizes text with escape sequences" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
          token :IDENT, /[a-z]+/
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      # Test with escaped delimiter
      tokens = compiled.tokenize("hello{[{]}world{[test]}")
      names = tokens.map(&:name)
      texts = tokens.map(&:text)

      expect(names).to eq([:TEXT, :IDENT, :CLOSE])
      expect(texts[0]).to eq("hello{[{]}world")
      expect(texts[1]).to eq("test")
      expect(texts[2]).to eq("]}")
    end

    it "tokenizes text without escape sequences" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
          token :IDENT, /[a-z]+/
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      # Test without escaped delimiter
      tokens = compiled.tokenize("hello{[test]}")
      names = tokens.map(&:name)
      texts = tokens.map(&:text)

      expect(names).to eq([:TEXT, :IDENT, :CLOSE])
      expect(texts[0]).to eq("hello")
      expect(texts[1]).to eq("test")
    end

    it "handles multiple escape sequences" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
          token :IDENT, /[a-z]+/
          token :CLOSE, "]}", pop: true
        end
        error :INVALID
      end.compile

      tokens = compiled.tokenize("a{[{]}b{[{]}c{[x]}")
      names = tokens.map(&:name)
      texts = tokens.map(&:text)

      expect(names).to eq([:TEXT, :IDENT, :CLOSE])
      expect(texts[0]).to eq("a{[{]}b{[{]}c")
      expect(texts[1]).to eq("x")
    end
  end

  describe "keyword table compilation" do
    it "creates keyword table with correct base_token_id" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        error :INVALID
      end.compile

      expect(compiled.keyword_tables.size).to eq(1)
      table = compiled.keyword_tables.first
      expect(table.base_token_id).to eq(compiled.token_id(:IDENT))
    end

    it "creates keyword table with all keywords" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
        keyword :WHILE, "while"
        error :INVALID
      end.compile

      table = compiled.keyword_tables.first
      expect(table.keywords.keys).to contain_exactly("if", "else", "while")
    end

    it "maps keyword strings to correct token IDs" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
        error :INVALID
      end.compile

      table = compiled.keyword_tables.first
      expect(table.keywords["if"]).to eq(compiled.token_id(:IF))
      expect(table.keywords["else"]).to eq(compiled.token_id(:ELSE))
    end
  end

  describe "version handling" do
    it "uses default version 1" do
      compiled = LexerKit.build do
        token :A, "a"
        error :INVALID
      end.compile

      expect(compiled.version).to eq(1)
    end

    it "respects custom version" do
      compiled = LexerKit.build do
        version 42
        token :A, "a"
        error :INVALID
      end.compile

      expect(compiled.version).to eq(42)
    end
  end

  describe "token metadata" do
    it "stores metadata for tokens" do
      compiled = LexerKit.build do
        token :OPEN, "{[", meta: { strip: :before }
        token :CLOSE, "]}", meta: { strip: :after }
        token :IDENT, /[a-z]+/
        error :INVALID
      end.compile

      expect(compiled.token_meta[compiled.token_id(:OPEN)]).to eq({ strip: :before })
      expect(compiled.token_meta[compiled.token_id(:CLOSE)]).to eq({ strip: :after })
      expect(compiled.token_meta[compiled.token_id(:IDENT)]).to be_nil
    end

    it "provides token_meta_for helper" do
      compiled = LexerKit.build do
        token :A, "a", meta: { category: "letter" }
        token :B, "b"
        error :INVALID
      end.compile

      expect(compiled.token_meta_for(compiled.token_id(:A))).to eq({ category: "letter" })
      expect(compiled.token_meta_for(compiled.token_id(:B))).to eq({})
    end

    it "passes metadata to Token via make_token" do
      compiled = LexerKit.build do
        token :A, "a", meta: { foo: "bar" }
        error :INVALID
      end.compile

      token = compiled.make_token(compiled.token_id(:A), 0, 1, input: "a")
      expect(token.meta).to eq({ foo: "bar" })
    end

    it "passes metadata to Token via tokenize" do
      compiled = LexerKit.build do
        token :A, "a", meta: { foo: "bar" }
        error :INVALID
      end.compile

      compiled.load_native!
      token = compiled.tokenize("a").first
      expect(token.meta).to eq({ foo: "bar" })
    end
  end
end
