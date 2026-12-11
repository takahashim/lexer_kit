# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Builder::Compiler do
  describe "token compilation" do
    it "generates correct token_names order" do
      compiled = LexerKit.build do
        token :A, "a"
        token :B, "b"
        token :C, /c+/
      end.compile

      # :INVALID is reserved at ID 1, user tokens start at ID 8
      expect(compiled.tokens).to eq([:INVALID, :A, :B, :C])
      expect(compiled.token_id(:INVALID)).to eq(LexerKit::INVALID_TOKEN_ID)
      expect(compiled.token_id(:A)).to eq(LexerKit::FIRST_USER_TOKEN_ID)
    end

    it "generates KEYWORD_LOOKUP instruction for regex with keywords" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::KEYWORD_LOOKUP)
    end

    it "does not generate KEYWORD_LOOKUP when no keywords defined" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :NUMBER, /[0-9]+/
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).not_to include(LexerKit::IR::Opcode::KEYWORD_LOOKUP)
    end

    it "includes keywords in token_names" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
      end.compile

      expect(compiled.tokens).to include(:IF, :ELSE)
    end

    it "separates mode_names from token_names" do
      compiled = LexerKit.build do
        token :A, "a", push: :inner
        mode :inner do
          token :B, "b", pop: true
        end
      end.compile

      # :INVALID is reserved at ID 1, user tokens start at ID 8
      expect(compiled.tokens).to eq([:INVALID, :A, :B])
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
      end.compile

      default_offset = compiled.mode_offset(:default)
      inner_offset = compiled.mode_offset(:inner)

      expect(default_offset).to be_a(Integer)
      expect(inner_offset).to be_a(Integer)
      expect(default_offset).not_to eq(inner_offset)
    end

    it "generates DFA_RUN_IF_MATCH with embedded fail target for single-candidate regex" do
      # When there's only one regex candidate starting with a given byte,
      # the compiler uses the optimized DFA_RUN_IF_MATCH opcode with embedded fail target
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::DFA_RUN_IF_MATCH)

      # DFA_RUN_IF_MATCH encodes both dfa_id and fail_target in arg
      dfa_run_if_match_instr = compiled.instructions.find do |i|
        i.opcode == LexerKit::IR::Opcode::DFA_RUN_IF_MATCH
      end

      # Verify encoding: (dfa_id << 16) | fail_target
      dfa_id = (dfa_run_if_match_instr.arg >> 16) & 0xFF
      fail_target = dfa_run_if_match_instr.arg & 0xFFFF

      expect(dfa_id).to eq(0) # First DFA
      expect(fail_target).to be > 0 # Valid jump target
      expect(fail_target).to be < compiled.instructions.size # Within bounds
    end

    it "generates DFA_RUN for multiple-candidate regex tokens" do
      # When multiple regex tokens can match the same starting byte,
      # the compiler uses DFA_RUN with best-match tracking
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :KEYWORD_IF, /if/
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      # Multiple candidates use DFA_RUN (not DFA_RUN_IF_MATCH) with best-match tracking
      # SET_MATCH combines order/action tracking and best-match update
      expect(opcodes).to include(LexerKit::IR::Opcode::DFA_RUN)
      expect(opcodes).to include(LexerKit::IR::Opcode::CLEAR_BEST)
      expect(opcodes).to include(LexerKit::IR::Opcode::SET_MATCH)
    end

    it "generates SWITCH_BYTE for literal tokens" do
      compiled = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::SWITCH_BYTE)
    end

    it "generates MATCH_LITERAL_OR_JUMP for single literal candidate" do
      # Each literal starts with a unique first byte, so each is a single candidate
      compiled = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
        token :ARROW, "->"
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP)

      # MATCH_LITERAL_OR_JUMP performs literal match with embedded fail target
      # For single-candidate literals, we should use the optimized opcode
      match_literal_or_jump_count = opcodes.count { |op| op == LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP }
      expect(match_literal_or_jump_count).to be >= 1
    end

    it "encodes MATCH_LITERAL_OR_JUMP with const_id and fail_target" do
      compiled = LexerKit.build do
        token :ARROW, "->"
      end.compile

      match_literal_or_jump_instr = compiled.instructions.find do |i|
        i.opcode == LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP
      end

      expect(match_literal_or_jump_instr).not_to be_nil

      # Verify encoding: (const_id << 16) | fail_target
      const_id = (match_literal_or_jump_instr.arg >> 16) & 0xFF
      fail_target = match_literal_or_jump_instr.arg & 0xFFFF

      expect(const_id).to be_a(Integer)
      expect(fail_target).to be > 0 # Valid jump target
      expect(fail_target).to be < compiled.instructions.size # Within bounds
    end

    it "correctly tokenizes with MATCH_LITERAL_OR_JUMP optimization" do
      compiled = LexerKit.build do
        token :LBRACE, "{"
        token :RBRACE, "}"
        token :ARROW, "->"
      end.compile

      compiled.load_native!
      tokens = compiled.tokenize("{->}")
      names = tokens.map(&:name)

      expect(names).to eq([:LBRACE, :ARROW, :RBRACE])
    end

    it "generates EMIT_AND_JUMP for simple tokens without push/pop" do
      compiled = LexerKit.build do
        token :A, "a"
        token :B, "b"
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT_AND_JUMP)

      # EMIT_AND_JUMP replaces separate EMIT + JUMP, so the count should be lower
      opcodes.count { |op| op == LexerKit::IR::Opcode::EMIT }
      emit_and_jump_count = opcodes.count { |op| op == LexerKit::IR::Opcode::EMIT_AND_JUMP }

      # Simple tokens should use EMIT_AND_JUMP, not separate EMIT
      expect(emit_and_jump_count).to be >= 2
    end

    it "encodes EMIT_AND_JUMP with token_id and jump_target" do
      compiled = LexerKit.build do
        token :A, "a"
      end.compile

      emit_and_jump_instr = compiled.instructions.find do |i|
        i.opcode == LexerKit::IR::Opcode::EMIT_AND_JUMP
      end

      expect(emit_and_jump_instr).not_to be_nil

      # Verify encoding: (token_id << 14) | jump_target (10+14 bits)
      token_id = (emit_and_jump_instr.arg >> 14) & 0x3FF
      jump_target = emit_and_jump_instr.arg & 0x3FFF

      expect(token_id).to eq(compiled.token_id(:A))
      expect(jump_target).to eq(0) # Should jump back to start (loop_start)
    end

    it "generates EMIT (not EMIT_AND_JUMP) for tokens with push" do
      compiled = LexerKit.build do
        token :OPEN, "{", push: :inner
        mode :inner do
          token :CLOSE, "}", pop: true
        end
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      # Tokens with push need separate EMIT + PUSH_MODE, not EMIT_AND_JUMP
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT)
      expect(opcodes).to include(LexerKit::IR::Opcode::PUSH_MODE)
    end

    it "generates EMIT (not EMIT_AND_JUMP) for tokens with pop" do
      compiled = LexerKit.build do
        token :OPEN, "{", push: :inner
        mode :inner do
          token :CLOSE, "}", pop: true
        end
      end.compile

      # Find instructions in inner mode (after mode offset)
      inner_offset = compiled.mode_offset(:inner)
      inner_instrs = compiled.instructions[inner_offset..]

      # pop tokens use separate EMIT + POP_MODE
      inner_opcodes = inner_instrs.map(&:opcode)
      expect(inner_opcodes).to include(LexerKit::IR::Opcode::EMIT)
      expect(inner_opcodes).to include(LexerKit::IR::Opcode::POP_MODE)
    end

    it "correctly tokenizes with EMIT_AND_JUMP optimization" do
      compiled = LexerKit.build do
        token :A, "a"
        token :B, "b"
        token :C, "c"
      end.compile

      compiled.load_native!
      tokens = compiled.tokenize("abcabc")
      names = tokens.map(&:name)

      expect(names).to eq([:A, :B, :C, :A, :B, :C])
    end

    it "generates EMIT for non-skip tokens with push/pop" do
      compiled = LexerKit.build do
        token :A, "a", push: :inner
        mode :inner do
          token :B, "b", pop: true
        end
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT)
    end

    it "generates EMIT_SKIP_AND_JUMP for skip tokens" do
      compiled = LexerKit.build do
        token :WS, /\s+/, skip: true
        token :A, "a"
      end.compile

      opcodes = compiled.instructions.map(&:opcode)
      # Without push/pop, EMIT_SKIP + JUMP is optimized to EMIT_SKIP_AND_JUMP
      expect(opcodes).to include(LexerKit::IR::Opcode::EMIT_SKIP_AND_JUMP)
    end

    it "shares handler for bytes with same candidate set" do
      # When a regex like /[a-z]+/ has 26 first bytes, all pointing to the same
      # candidate set, they should share a single handler instead of 26 copies
      compiled = LexerKit.build do
        token :LOWER, /[a-z]+/
      end.compile

      # All 26 bytes (a-z) should point to the same offset in the jump table
      jump_table = compiled.jump_tables.first
      offsets_for_lower = (("a".ord)..("z".ord)).map { |b| jump_table.entries[b] }
      expect(offsets_for_lower.uniq.size).to eq(1) # All same offset
    end

    it "groups bytes with different candidate sets separately" do
      # When candidate sets differ, they should have different handlers
      compiled = LexerKit.build do
        token :LOWER, /[a-z]+/
        token :DIGIT, /[0-9]+/
      end.compile

      jump_table = compiled.jump_tables.first

      # a-z should all share one offset
      offsets_for_lower = (("a".ord)..("z".ord)).map { |b| jump_table.entries[b] }
      expect(offsets_for_lower.uniq.size).to eq(1)

      # 0-9 should all share one offset (different from a-z)
      offsets_for_digit = (("0".ord)..("9".ord)).map { |b| jump_table.entries[b] }
      expect(offsets_for_digit.uniq.size).to eq(1)

      # The two groups should have different offsets
      expect(offsets_for_lower.first).not_to eq(offsets_for_digit.first)
    end

    it "separates overlapping candidate sets correctly" do
      # When some bytes have overlapping candidates, they form different groups
      compiled = LexerKit.build do
        token :LOWER, /[a-z]+/
        token :HEX, /[a-f0-9]+/
      end.compile

      jump_table = compiled.jump_tables.first

      # a-f have both LOWER and HEX as candidates (one group)
      offsets_for_af = (("a".ord)..("f".ord)).map { |b| jump_table.entries[b] }
      expect(offsets_for_af.uniq.size).to eq(1)

      # g-z have only LOWER as candidate (another group)
      offsets_for_gz = (("g".ord)..("z".ord)).map { |b| jump_table.entries[b] }
      expect(offsets_for_gz.uniq.size).to eq(1)

      # 0-9 have only HEX as candidate (third group)
      offsets_for_digit = (("0".ord)..("9".ord)).map { |b| jump_table.entries[b] }
      expect(offsets_for_digit.uniq.size).to eq(1)

      # All three groups should have different offsets
      expect(offsets_for_af.first).not_to eq(offsets_for_gz.first)
      expect(offsets_for_af.first).not_to eq(offsets_for_digit.first)
      expect(offsets_for_gz.first).not_to eq(offsets_for_digit.first)
    end
  end

  describe "delimited compilation" do
    it "generates SCAN_UNTIL instruction" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[" do
          token :IDENT, /[a-z]+/
          token :CLOSE, "]}", pop: true
        end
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
      end.compile

      expect(compiled.modes).to include(:TEXT_inner)
    end

    it "stores delimiter in constant pool" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[" do
          token :CLOSE, "]}", pop: true
        end
      end.compile

      # Constant pool should contain the delimiter
      expect(compiled.constant_pool.size).to be >= 1
    end

    it "generates SCAN_UNTIL_ESCAPE instruction with escape option" do
      compiled = LexerKit.build do
        delimited :TEXT, delimiter: "{[", escape: "{[{]}" do
          token :CLOSE, "]}", pop: true
        end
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
      end.compile

      table = compiled.keyword_tables.first
      expect(table.keywords.keys).to contain_exactly("if", "else", "while")
    end

    it "maps keyword strings to correct token IDs" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
      end.compile

      table = compiled.keyword_tables.first
      expect(table.keywords["if"]).to eq(compiled.token_id(:IF))
      expect(table.keywords["else"]).to eq(compiled.token_id(:ELSE))
    end

    it "gives each mode the keywords of that mode" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :OPEN, "(", push: :inner
        token :WS, /\s+/, skip: true
        keyword :IF, "if"
        mode :inner do
          token :IDENT, /[a-z]+/
          token :CLOSE, ")", pop: true
          token :WS, /\s+/, skip: true
          keyword :ELSE, "else"
        end
      end.compile

      expect(compiled.keyword_tables.map { |t| t.keywords.keys }).to contain_exactly(["if"], ["else"])
      names = compiled.tokenize("if else (if else)").map(&:name)
      expect(names).to eq(%i[IF IDENT OPEN IDENT ELSE CLOSE])
    end

    it "shares one table between tokens with the same keywords" do
      compiled = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :OPEN, "(", push: :inner
        keyword :IF, "if"
        mode :inner do
          token :IDENT, /[a-z]+/
          token :CLOSE, ")", pop: true
          keyword :IF, "if"
        end
      end.compile

      expect(compiled.keyword_tables.size).to eq(1)
    end
  end

  describe "version handling" do
    it "uses default version 1" do
      compiled = LexerKit.build do
        token :A, "a"
      end.compile

      expect(compiled.version).to eq(1)
    end

    it "respects custom version" do
      compiled = LexerKit.build do
        version 42
        token :A, "a"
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
      end.compile

      expect(compiled.token_meta[compiled.token_id(:OPEN)]).to eq({ strip: :before })
      expect(compiled.token_meta[compiled.token_id(:CLOSE)]).to eq({ strip: :after })
      expect(compiled.token_meta[compiled.token_id(:IDENT)]).to be_nil
    end

    it "provides token_meta_for helper" do
      compiled = LexerKit.build do
        token :A, "a", meta: { category: "letter" }
        token :B, "b"
      end.compile

      expect(compiled.token_meta_for(compiled.token_id(:A))).to eq({ category: "letter" })
      expect(compiled.token_meta_for(compiled.token_id(:B))).to eq({})
    end

    it "passes metadata to Token via make_token" do
      compiled = LexerKit.build do
        token :A, "a", meta: { foo: "bar" }
      end.compile

      token = compiled.make_token(compiled.token_id(:A), 0, 1, input: "a")
      expect(token.meta).to eq({ foo: "bar" })
    end

    it "passes metadata to Token via tokenize" do
      compiled = LexerKit.build do
        token :A, "a", meta: { foo: "bar" }
      end.compile

      compiled.load_native!
      token = compiled.tokenize("a").first
      expect(token.meta).to eq({ foo: "bar" })
    end
  end
end
