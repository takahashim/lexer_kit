# frozen_string_literal: true

require "spec_helper"
require "json"
require "zlib"
require "base64"

# Limits of the program binary (docs/ir-spec.md §3, §5) and the mode ID order.
#
# The expected tokens here follow from the definitions, not from comparing two loading
# paths: both paths share the compiler, so a comparison cannot catch the compiler's own
# mistakes (docs/plans/rust-core-nupur.ja.md, stage 2).
RSpec.describe "Program binary limits" do
  def names(program, input)
    program.tokenize(input).map(&:name)
  end

  describe "constants longer than 65,535 bytes" do
    [65_535, 65_536].each do |size|
      it "round-trips a #{size}-byte constant through the constant pool" do
        pool = LexerKit::IR::ConstantPool.new
        pool.add("a")
        pool.add("x" * size)
        restored, consumed = LexerKit::IR::ConstantPool.from_binary(pool.to_binary)

        expect(consumed).to eq(pool.to_binary.bytesize)
        expect(restored.entries).to eq(pool.entries)
      end
    end

    it "keeps duplicate constants at their own positions" do
      pool = LexerKit::IR::ConstantPool.new
      pool.add("ab")
      pool.add_uninterned("ab")
      restored, = LexerKit::IR::ConstantPool.from_binary(pool.to_binary)

      expect(restored.entries).to eq(%w[ab ab])
      expect(restored.add("ab")).to eq(0)
    end

    it "compiles and runs literals whose trie is longer than 65,535 bytes" do
      # Same first byte, so all 400 literals share one trie of about 96 KB.
      literals = (0...400).map { |i| "t#{format('%03d', i)}#{'q' * 12};" }
      program = LexerKit.build do
        literals.each_with_index { |lit, i| token :"T#{i}", lit }
      end.compile

      expect(program.constant_pool.entries.map(&:bytesize).max).to be > 65_535
      expect(names(program, literals[5] + literals[399] + literals[200])).to eq(%i[T5 T399 T200])

      restored = LexerKit::IR::CompiledProgram.from_binary(program.to_binary)
      expect(restored.constant_pool.entries).to eq(program.constant_pool.entries)
    end
  end

  describe "operands packed into 10 + 14 bits" do
    def literal_lexer(count)
      LexerKit.build do
        count.times { |i| token :"T#{i}", "t#{i};" }
      end
    end

    it "accepts 1,016 tokens (the last one has ID 1023)" do
      program = literal_lexer(1016).compile
      expect(names(program, "t5;t1015;t1000;")).to eq(%i[T5 T1015 T1000])
    end

    it "rejects a 1,017th token instead of emitting a wrong token" do
      expect { literal_lexer(1017).compile }
        .to raise_error(LexerKit::CompileError, /token ID of :T1016 is 1024.*at most 1023/)
    end

    it "rejects a jump target beyond instruction offset 16,383" do
      # Each mode compiles to roughly 460 instructions; 40 of them pass offset 16,383.
      builder = LexerKit.build do
        token :OPEN, "<", push: :m0
        40.times do |i|
          mode(:"m#{i}") do
            150.times { |j| token :"F#{j}", /f#{j}!+/ }
            token :GO, "g", push: :"m#{i + 1}" if i < 39
            token :X, "x", pop: true
          end
        end
      end

      expect { builder.compile }.to raise_error(LexerKit::CompileError, /jump target .* at most 16383/)
    end
  end

  describe "mode IDs" do
    it "enters the mode a push names, whatever order the modes are referenced in" do
      program = LexerKit.build do
        token :LT, "<", push: :second
        token :LB, "[", push: :first
        mode(:first) do
          token :F, /b+/
          token :X, "x", pop: true
        end
        mode(:second) do
          token :S, /b+/
          token :X, "x", pop: true
        end
      end.compile

      expect(program.mode_names).to eq(program.mode_offsets.keys)
      expect(names(program, "<bbx[bbx")).to eq(%i[LT S X LB F X])
    end

    context "with a binary whose mode list is out of mode ID order" do
      let(:program) do
        LexerKit.build do
          token :A, "a", push: :aa
          mode(:aa) { token :X, "x", pop: true }
          mode(:bb) { token :Y, "y", pop: true }
        end.compile
      end

      # Swap the two names in mode_names (the only place they are adjacent), leaving the
      # mode list (name → offset) as it is.
      let(:swapped) do
        binary = program.to_binary
        names = "\x00\x02aa\x00\x02bb".b
        expect(binary.scan(names).size).to eq(1)
        binary.sub(names, "\x00\x02bb\x00\x02aa".b)
      end

      it "is rejected by the Ruby decoder" do
        expect { LexerKit::IR::CompiledProgram.from_binary(swapped) }
          .to raise_error(LexerKit::InvalidBinaryError, /not in mode ID order/)
      end

      it "is rejected by the native loader" do
        skip "Native extension not available" unless LexerKit.native?

        expect { program.load_rust_native(swapped) }
          .to raise_error(LexerKit::InvalidBinaryError, /mode list is not in mode ID order/)
      end
    end

    it "refuses to encode a program whose mode list is out of mode ID order" do
      program = LexerKit::IR::CompiledProgram.new(
        instructions: [LexerKit::IR::Instruction.new(LexerKit::IR::Opcode::HALT)],
        modes: { default: 0, b: 0, a: 0 },
        mode_names: %i[default a b]
      )

      expect { program.to_binary }.to raise_error(ArgumentError, /not in mode ID order/)
    end
  end

  describe "fields checked when encoding" do
    def dfa(state_count:, transitions: nil, accept_states: {})
      LexerKit::IR::DFATable.new(
        state_count: state_count,
        byte_class: Array.new(256, 0),
        transitions: transitions || Array.new(state_count, 0),
        accept_states: accept_states
      )
    end

    it "rejects a DFA with more than 65,535 states" do
      expect { dfa(state_count: 65_536).to_binary }.to raise_error(ArgumentError, /number of DFA states/)
    end

    it "rejects a DFA transition target beyond u16" do
      expect { dfa(state_count: 2, transitions: [0, 65_536]).to_binary }
        .to raise_error(ArgumentError, /DFA transition target/)
    end

    it "rejects a jump table offset beyond u24" do
      table = LexerKit::IR::JumpTable.new(entries: { 97 => 0x100_0000 }, default_offset: 0)
      expect { table.to_binary }.to raise_error(ArgumentError, /jump table offset/)
    end

    it "rejects a name longer than 65,535 bytes" do
      program = LexerKit::IR::CompiledProgram.new(
        instructions: [],
        token_names: [:"#{'n' * 65_536}"]
      )
      expect { program.to_binary }.to raise_error(ArgumentError, /length of a token name/)
    end

    it "makes compile raise CompileError for a definition that does not fit" do
      long_name = :"#{'n' * 65_536}"
      expect { LexerKit.build { token long_name, "a" }.compile }
        .to raise_error(LexerKit::CompileError, /length of a token name/)
    end

    it "rejects an instruction whose opcode or operand does not fit" do
      expect { LexerKit::IR::Instruction.new(LexerKit::IR::Opcode::JUMP, 2**24).to_binary }
        .to raise_error(ArgumentError, /operand of JUMP/)
      expect { LexerKit::IR::Instruction.new(0x100).to_binary }.to raise_error(ArgumentError, /opcode/)
    end
  end

  describe "artifacts of format versions 3 and 4" do
    let(:program) { LexerKit.build { token :WORD, /[a-z]+/ }.compile }

    [3, 4].each do |version|
      it "are not read: version #{version}" do
        old = program.to_binary.dup
        old[4, 2] = [version].pack("S>")
        expect { LexerKit::IR::CompiledProgram.from_binary(old) }
          .to raise_error(LexerKit::InvalidBinaryError, /unsupported format version: #{version}/)

        artifact = LexerKit::Format::LKB1.new(program).send(:encode_container, old, format_version: version)
        expect { LexerKit::Format::LKB1.decode(artifact) }.to raise_error(LexerKit::IntegrityError, /format version: #{version}/)
      end
    end

    it "the native extension refuses a version 4 binary too" do
      old = program.to_binary.dup
      old[4, 2] = [4].pack("S>")
      fresh = LexerKit::IR::Serializer.from_binary(program.to_binary)
      expect { fresh.load_rust_native(old) }.to raise_error(LexerKit::InvalidBinaryError, /format version/)
    end
  end
end
