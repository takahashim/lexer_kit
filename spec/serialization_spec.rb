# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe "Serialization" do
  describe "binary round-trip" do
    it "serializes and deserializes simple lexer" do
      builder = LexerKit.build do
        token :PLUS, "+"
        token :MINUS, "-"
        token :WS, /[ \t]+/, skip: true
      end

      original = builder.compile

      # Binary round-trip
      binary = original.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      expect(restored.version).to eq(original.version)
      expect(restored.token_names).to eq(original.token_names)
      expect(restored.modes).to eq(original.modes)
      expect(restored.instructions.size).to eq(original.instructions.size)
    end

    it "preserves DFA tables" do
      builder = LexerKit.build do
        token :IDENT, /[a-z]+/
        token :NUMBER, /[0-9]+/
      end

      original = builder.compile
      binary = original.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      expect(restored.dfa_tables.size).to eq(original.dfa_tables.size)

      original.dfa_tables.each_with_index do |orig_dfa, idx|
        rest_dfa = restored.dfa_tables[idx]
        expect(rest_dfa.state_count).to eq(orig_dfa.state_count)
        expect(rest_dfa.class_count).to eq(orig_dfa.class_count)
        expect(rest_dfa.byte_class).to eq(orig_dfa.byte_class)
        expect(rest_dfa.transitions).to eq(orig_dfa.transitions)
        expect(rest_dfa.accept_states).to eq(orig_dfa.accept_states)
      end
    end

    it "preserves constant pool" do
      builder = LexerKit.build do
        token :ARROW, "->"
        token :DOUBLE_ARROW, "=>"
        token :LBRACE, "{"
      end

      original = builder.compile
      binary = original.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      expect(restored.constant_pool.size).to eq(original.constant_pool.size)

      original.constant_pool.entries.each_with_index do |entry, idx|
        expect(restored.constant_pool.get(idx)).to eq(entry)
      end
    end

    it "preserves token and mode names that are not ASCII" do
      original = LexerKit.build do
        token :開き, "(", push: :中
        mode :中 do
          token :閉じ, ")", pop: true
        end
      end.compile
      restored = LexerKit::IR::CompiledProgram.from_binary(original.to_binary)

      expect(restored.token_id(:開き)).to eq(original.token_id(:開き))
      expect(restored.mode_id(:中)).to eq(original.mode_id(:中))
      expect(restored.tokenize("()").map(&:name)).to eq([:開き, :閉じ])
    end
  end

  describe "DFATable binary format" do
    it "round-trips correctly" do
      regex = LexerKit::DFA::RegexAST::Regex.parse(/[a-z]+/)
      dfa = LexerKit::DFA.compile_regex(regex, 1)

      binary = dfa.to_binary
      restored, _consumed = LexerKit::IR::DFATable.from_binary(binary)

      expect(restored.state_count).to eq(dfa.state_count)
      expect(restored.class_count).to eq(dfa.class_count)
      expect(restored.byte_class).to eq(dfa.byte_class)
      expect(restored.transitions).to eq(dfa.transitions)
      expect(restored.accept_states).to eq(dfa.accept_states)
    end
  end

  describe "Instruction binary format" do
    it "encodes and decodes correctly" do
      instr = LexerKit::IR::Instruction.new(LexerKit::IR::Opcode::EMIT, 12345)

      binary = instr.to_binary
      expect(binary.bytesize).to eq(4)

      restored = LexerKit::IR::Instruction.from_binary(binary)
      expect(restored.opcode).to eq(instr.opcode)
      expect(restored.arg).to eq(instr.arg)
    end

    it "handles large arguments" do
      # 24-bit max value
      instr = LexerKit::IR::Instruction.new(LexerKit::IR::Opcode::JUMP, 0xFFFFFF)

      binary = instr.to_binary
      restored = LexerKit::IR::Instruction.from_binary(binary)

      expect(restored.arg).to eq(0xFFFFFF)
    end
  end

  describe "JumpTable binary format" do
    it "round-trips correctly" do
      table = LexerKit::IR::JumpTable.new(
        entries: { 0x2B => 100, 0x2D => 200 },
        default_offset: 300
      )

      binary = table.to_binary
      restored, _consumed = LexerKit::IR::JumpTable.from_binary(binary)

      expect(restored.default_offset).to eq(table.default_offset)
      expect(restored.entries).to eq(table.entries)
    end
  end

  describe "ConstantPool binary format" do
    it "round-trips correctly" do
      pool = LexerKit::IR::ConstantPool.new
      pool.add("hello")
      pool.add("world")
      pool.add("test")

      binary = pool.to_binary
      restored, _consumed = LexerKit::IR::ConstantPool.from_binary(binary)

      expect(restored.size).to eq(pool.size)
      expect(restored.get(0)).to eq("hello")
      expect(restored.get(1)).to eq("world")
      expect(restored.get(2)).to eq("test")
    end
  end

  describe "FORMAT_VERSION 2 features" do
    describe "keyword table preservation" do
      let(:original) do
        LexerKit.build do
          token :IDENT, /[a-z]+/
          keyword :IF, "if"
          keyword :ELSE, "else"
          keyword :WHILE, "while"
        end.compile
      end

      it "preserves keyword tables through binary round-trip" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.keyword_tables.size).to eq(original.keyword_tables.size)
      end

      it "preserves keyword table base_token_id" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        original.keyword_tables.each_with_index do |table, i|
          expect(restored.keyword_tables[i].base_token_id).to eq(table.base_token_id)
        end
      end

      it "preserves keyword table mappings" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        original.keyword_tables.each_with_index do |table, i|
          expect(restored.keyword_tables[i].keywords).to eq(table.keywords)
        end
      end

      it "preserves keyword token names" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.tokens).to include(:IF, :ELSE, :WHILE)
      end
    end

    describe "mode_names preservation" do
      let(:original) do
        LexerKit.build do
          token :DQUOTE, '"', push: :string
          mode :string do
            token :CONTENT, /[^"\\]+/
            token :ESCAPE, /\\./
            token :DQUOTE, '"', pop: true
          end
        end.compile
      end

      it "preserves mode_names through binary round-trip" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.modes).to eq(original.modes)
      end

      it "keeps mode_names separate from token_names" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.tokens).not_to include(:default, :string)
        expect(restored.modes).to include(:default, :string)
      end

      it "preserves mode offsets" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.mode_offset(:default)).to eq(original.mode_offset(:default))
        expect(restored.mode_offset(:string)).to eq(original.mode_offset(:string))
      end
    end

    describe "delimited mode preservation" do
      let(:original) do
        LexerKit.build do
          delimited :TEXT, delimiter: "{[" do
            token :IDENT, /[a-z]+/
            token :CLOSE, "]}", pop: true
          end
        end.compile
      end

      it "preserves delimited inner mode through binary round-trip" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.modes).to include(:TEXT_inner)
        expect(restored.mode_offset(:TEXT_inner)).to eq(original.mode_offset(:TEXT_inner))
      end

      it "preserves delimiter in constant pool" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.constant_pool.size).to eq(original.constant_pool.size)
      end
    end

    describe "version preservation" do
      it "preserves custom version" do
        original = LexerKit.build do
          version 42
          token :A, "a"
        end.compile

        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.version).to eq(42)
      end
    end

    describe "complete round-trip" do
      let(:original) do
        LexerKit.build do
          version 99
          token :IDENT, /[a-z]+/
          token :NUMBER, /[0-9]+/
          keyword :IF, "if"
          keyword :ELSE, "else"
          token :LBRACE, "{", push: :block
          mode :block do
            token :CONTENT, /[^}]+/
            token :RBRACE, "}", pop: true
          end
        end.compile
      end

      it "preserves all fields through binary round-trip" do
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.version).to eq(original.version)
        expect(restored.tokens).to eq(original.tokens)
        expect(restored.modes).to eq(original.modes)
        expect(restored.keyword_tables.size).to eq(original.keyword_tables.size)
        expect(restored.instructions.size).to eq(original.instructions.size)
        expect(restored.dfa_tables.size).to eq(original.dfa_tables.size)
        expect(restored.jump_tables.size).to eq(original.jump_tables.size)
        expect(restored.constant_pool.size).to eq(original.constant_pool.size)
      end
    end
  end

  describe "file-based round-trip" do
    require "tempfile"

    let(:original) do
      LexerKit.build do
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        keyword :ELSE, "else"
        mode :inner do
          token :X, "x", pop: true
        end
      end.compile
    end

    it "works through temporary file (binary)" do
      Tempfile.create(["lexer", ".bin"]) do |f|
        f.binmode
        f.write(original.to_binary)
        f.flush

        loaded = LexerKit::IR::CompiledProgram.from_binary(File.binread(f.path))

        expect(loaded.tokens).to eq(original.tokens)
        expect(loaded.modes).to eq(original.modes)
        expect(loaded.keyword_tables.size).to eq(original.keyword_tables.size)
      end
    end
  end

  describe "KeywordTable binary format" do
    it "round-trips correctly" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 5,
        keywords: { "if" => 10, "else" => 11, "while" => 12 }
      )

      binary = table.to_binary
      restored, _consumed = LexerKit::IR::KeywordTable.from_binary(binary)

      expect(restored.base_token_id).to eq(table.base_token_id)
      expect(restored.keywords).to eq(table.keywords)
    end

    it "handles empty keywords" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 0,
        keywords: {}
      )

      binary = table.to_binary
      restored, _consumed = LexerKit::IR::KeywordTable.from_binary(binary)

      expect(restored.base_token_id).to eq(0)
      expect(restored.keywords).to eq({})
    end

    it "handles unicode keywords" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "もし" => 2, "なら" => 3 }
      )

      binary = table.to_binary
      restored, _consumed = LexerKit::IR::KeywordTable.from_binary(binary)

      expect(restored.keywords).to eq(table.keywords)
    end
  end

  describe "token metadata serialization" do
    it "preserves token metadata through binary round-trip" do
      # NOTE: Symbol values become strings through JSON serialization
      original = LexerKit.build do
        token :OPEN, "{[", meta: { strip: "before", priority: 1 }
        token :CLOSE, "]}", meta: { strip: "after" }
        token :IDENT, /[a-z]+/
      end.compile

      binary = original.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      expect(restored.token_meta_for(restored.token_id(:OPEN))).to eq({ strip: "before", priority: 1 })
      expect(restored.token_meta_for(restored.token_id(:CLOSE))).to eq({ strip: "after" })
      expect(restored.token_meta_for(restored.token_id(:IDENT))).to eq({})
    end

    it "handles empty metadata" do
      original = LexerKit.build do
        token :A, "a"
        token :B, "b"
      end.compile

      binary = original.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      expect(restored.token_meta).to eq({})
    end

    it "handles complex metadata values" do
      original = LexerKit.build do
        token :A, "a", meta: { tags: ["keyword", "control"], nested: { foo: "bar" } }
      end.compile

      binary = original.to_binary
      restored = LexerKit::IR::CompiledProgram.from_binary(binary)

      meta = restored.token_meta_for(restored.token_id(:A))
      expect(meta[:tags]).to eq(["keyword", "control"])
      expect(meta[:nested]).to eq({ foo: "bar" })
    end
  end

  describe "a corrupted program binary" do
    let(:binary) do
      LexerKit.build do
        token :NUM, /[0-9]+/
        token :ARROW, "->"
        token :WS, /\s+/, skip: true
        token :IDENT, /[a-z]+/
        keyword :IF, "if"
        token :OPEN, "(", push: :inner, meta: { kind: "paren" }
        mode :inner do
          token :CLOSE, ")", pop: true
        end
      end.compile.to_binary
    end

    it "fails to decode with InvalidBinaryError and nothing else" do
      random = Random.new(1234)
      300.times do
        bytes = binary.dup
        3.times { bytes.setbyte(random.rand(bytes.bytesize), random.rand(256)) }
        bytes = bytes.byteslice(0, random.rand(bytes.bytesize)) if random.rand(4).zero?

        begin
          LexerKit::IR::Serializer.from_binary(bytes)
        rescue LexerKit::InvalidBinaryError
          nil
        end
        next unless LexerKit.native?

        begin
          LexerKit::IR::Serializer.from_binary(binary).load_rust_native(bytes)
        rescue LexerKit::InvalidBinaryError
          nil
        end
      end
    end
  end
end
