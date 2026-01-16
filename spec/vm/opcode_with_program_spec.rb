# frozen_string_literal: true

require_relative "../../lib/lexer_kit"
require_relative "../support/opcode_helpers"

# VM Opcode Specification - Program-dependent opcodes
#
# These opcodes require a CompiledProgram with constant_pool, DFA tables, etc.
# Separated from opcode_spec.rb to keep simple opcodes tests lightweight.
#
# These tests use table-driven dispatch (always available).
RSpec.describe "VM Opcode Specification (Program-dependent)" do
  before do
    skip "native extension required" unless LexerKit.native?
  end

  include LexerKit::TestSupport::OpcodeHelpers

  let(:initial) { LexerKit::VM::State.initial }

  describe "Literal Match Operations" do
    # Build a minimal CompiledProgram with constant pool
    let(:pool) { LexerKit::IR::ConstantPool.new }
    let(:hello_id) { pool.add("hello") }
    let(:program) do
      prog = LexerKit::IR::CompiledProgram.new(
        instructions: [],
        constant_pool: pool
      )
      prog.load_native!
      prog
    end

    describe "MATCH_LITERAL" do
      context "when literal matches" do
        it "advances pos by literal length" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "hello world",
            arg: hello_id,
            program: program
          )
          expect(result.pos).to eq(5)
        end

        it "sets failed to false" do
          state = initial.with(pos: 0, failed: true)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "hello world",
            arg: hello_id,
            program: program
          )
          expect(result.failed).to eq(false)
        end

        it "sets last_match_len to literal length" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "hello world",
            arg: hello_id,
            program: program
          )
          expect(result.last_match_len).to eq(5)
        end
      end

      context "when literal does not match" do
        it "does not advance pos" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "goodbye world",
            arg: hello_id,
            program: program
          )
          expect(result.pos).to eq(0)
        end

        it "sets failed to true" do
          state = initial.with(pos: 0, failed: false)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "goodbye world",
            arg: hello_id,
            program: program
          )
          expect(result.failed).to eq(true)
        end

        it "sets last_match_len to 0" do
          state = initial.with(pos: 0, last_match_len: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "goodbye world",
            arg: hello_id,
            program: program
          )
          expect(result.last_match_len).to eq(0)
        end
      end

      context "when input is shorter than literal" do
        it "sets failed to true" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: state,
            input: "hel",
            arg: hello_id,
            program: program
          )
          expect(result.failed).to eq(true)
        end
      end

      it "increments ip" do
        state = initial.with(pos: 0, ip: 5)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::MATCH_LITERAL,
          state: state,
          input: "hello world",
          arg: hello_id,
          program: program
        )
        expect(result.ip).to eq(6)
      end

      it "raises error when program is nil" do
        expect do
          LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: initial,
            input: "hello",
            arg: 0,
            program: nil
          )
        end.to raise_error(ArgumentError, /requires a compiled program/)
      end
    end

    describe "MATCH_LITERAL_OR_JUMP" do
      # arg encoding: encode_arg(high: const_id, low: fail_target)

      context "when literal matches" do
        it "advances pos by literal length" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "hello world",
            arg: arg,
            program: program
          )
          expect(result.pos).to eq(5)
        end

        it "increments ip (does not jump)" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0, ip: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "hello world",
            arg: arg,
            program: program
          )
          expect(result.ip).to eq(11)
        end

        it "sets failed to false" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0, failed: true)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "hello world",
            arg: arg,
            program: program
          )
          expect(result.failed).to eq(false)
        end

        it "sets last_match_len to literal length" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "hello world",
            arg: arg,
            program: program
          )
          expect(result.last_match_len).to eq(5)
        end
      end

      context "when literal does not match" do
        it "does not advance pos" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "goodbye world",
            arg: arg,
            program: program
          )
          expect(result.pos).to eq(0)
        end

        it "jumps to fail_target" do
          fail_target = 100
          arg = encode_arg(high: hello_id, low: fail_target)
          state = initial.with(pos: 0, ip: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "goodbye world",
            arg: arg,
            program: program
          )
          expect(result.ip).to eq(fail_target)
        end

        it "sets failed to true" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0, failed: false)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "goodbye world",
            arg: arg,
            program: program
          )
          expect(result.failed).to eq(true)
        end

        it "sets last_match_len to 0" do
          arg = encode_arg(high: hello_id, low: 100)
          state = initial.with(pos: 0, last_match_len: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: state,
            input: "goodbye world",
            arg: arg,
            program: program
          )
          expect(result.last_match_len).to eq(0)
        end
      end

      it "raises error when program is nil" do
        expect do
          LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: initial,
            input: "hello",
            arg: 0,
            program: nil
          )
        end.to raise_error(ArgumentError, /requires a compiled program/)
      end
    end
  end

  describe "DFA Operations" do
    # Helper to build DFA
    def build_dfa(pattern, token_id: 0)
      regex = LexerKit::DFA::RegexAST::Regex.parse(pattern)
      LexerKit::DFA.compile_regex(regex, token_id)
    end

    describe "DFA_RUN_IF_MATCH" do
      # arg encoding: (dfa_id << 14) | fail_target

      let(:dfa) { build_dfa(/[a-z]+/) }
      let(:fail_target) { 100 }
      let(:arg) { encode_arg(high: 0, low: fail_target) }
      let(:program) do
        prog = LexerKit::IR::CompiledProgram.new(
          instructions: [],
          dfa_tables: [dfa]
        )
        prog.load_native!
        prog
      end

      context "when DFA matches" do
        it "advances pos by match length" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "hello123",
            arg: arg,
            program: program
          )
          expect(result.pos).to eq(5) # "hello"
        end

        it "sets failed to false" do
          state = initial.with(pos: 0, failed: true)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "hello123",
            arg: arg,
            program: program
          )
          expect(result.failed).to eq(false)
        end

        it "sets last_match_len" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "hello123",
            arg: arg,
            program: program
          )
          expect(result.last_match_len).to eq(5)
        end

        it "increments ip (does not jump)" do
          state = initial.with(pos: 0, ip: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "hello123",
            arg: arg,
            program: program
          )
          expect(result.ip).to eq(11)
        end

        it "handles partial match at end of input" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "abc",
            arg: arg,
            program: program
          )
          expect(result.pos).to eq(3)
          expect(result.last_match_len).to eq(3)
          expect(result.failed).to eq(false)
        end
      end

      context "when DFA does not match" do
        it "does not advance pos" do
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "123",
            arg: arg,
            program: program
          )
          expect(result.pos).to eq(0)
        end

        it "sets failed to true" do
          state = initial.with(pos: 0, failed: false)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "123",
            arg: arg,
            program: program
          )
          expect(result.failed).to eq(true)
        end

        it "sets last_match_len to 0" do
          state = initial.with(pos: 0, last_match_len: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "123",
            arg: arg,
            program: program
          )
          expect(result.last_match_len).to eq(0)
        end

        it "jumps to fail_target" do
          state = initial.with(pos: 0, ip: 10)
          result = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: state,
            input: "123",
            arg: arg,
            program: program
          )
          expect(result.ip).to eq(fail_target)
        end
      end

      it "handles empty input (no match)" do
        state = initial.with(pos: 0)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
          state: state,
          input: "",
          arg: arg,
          program: program
        )
        expect(result.failed).to eq(true)
        expect(result.ip).to eq(fail_target)
      end

      it "decodes argument correctly (dfa_id from high 10 bits)" do
        # Create program with 2 DFAs
        dfa0 = build_dfa(/[a-z]+/)
        dfa1 = build_dfa(/[0-9]+/)
        program_multi = LexerKit::IR::CompiledProgram.new(
          instructions: [],
          dfa_tables: [dfa0, dfa1]
        )
        program_multi.load_native!

        # Use dfa_id=1, fail_target=50
        arg_dfa1 = encode_arg(high: 1, low: 50)
        state = initial.with(pos: 0)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
          state: state,
          input: "123abc",
          arg: arg_dfa1,
          program: program_multi
        )
        expect(result.pos).to eq(3) # matches "123" with dfa1
        expect(result.failed).to eq(false)
      end

      it "raises error when program is nil" do
        expect do
          LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::DFA_RUN_IF_MATCH,
            state: initial,
            input: "hello",
            arg: 0,
            program: nil
          )
        end.to raise_error(ArgumentError, /requires a compiled program/)
      end
    end
  end

  describe "Keyword Lookup Operations" do
    describe "KEYWORD_LOOKUP" do
      let(:keyword_table) do
        LexerKit::IR::KeywordTable.new(
          base_token_id: 1,
          keywords: { "if" => 10, "else" => 11, "while" => 12 }
        )
      end
      let(:program) do
        prog = LexerKit::IR::CompiledProgram.new(
          instructions: [],
          keyword_tables: [keyword_table]
        )
        prog.load_native!
        prog
      end

      it "looks up keyword in table and sets pending_token_id" do
        # Set mark=0, pos=2 to extract "if"
        state = initial.with(mark: 0, pos: 2)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "if x",
          arg: 0, # keyword_table_id
          program: program
        )

        expect(result.pending_token_id).to eq(10)
        expect(result.has_pending_token).to eq(true)
      end

      it "sets has_pending_token to true on keyword match" do
        state = initial.with(mark: 0, pos: 4, has_pending_token: false)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "else",
          arg: 0,
          program: program
        )

        expect(result.has_pending_token).to eq(true)
        expect(result.pending_token_id).to eq(11)
      end

      it "sets pending_token_id to base_token_id on no match" do
        # "foo" is not in keywords
        state = initial.with(mark: 0, pos: 3)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "foo",
          arg: 0,
          program: program
        )

        expect(result.pending_token_id).to eq(1) # base_token_id
        expect(result.has_pending_token).to eq(true)
      end

      it "extracts matched string from (mark..pos)" do
        # "while" at position 2..7
        state = initial.with(mark: 2, pos: 7)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "x while y",
          arg: 0,
          program: program
        )

        expect(result.pending_token_id).to eq(12) # "while"
      end

      it "increments ip" do
        state = initial.with(mark: 0, pos: 2, ip: 10)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "if",
          arg: 0,
          program: program
        )

        expect(result.ip).to eq(11)
      end

      it "handles zero-length match (mark == pos)" do
        state = initial.with(mark: 5, pos: 5)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "hello",
          arg: 0,
          program: program
        )

        # Empty string lookup returns base_token_id
        expect(result.pending_token_id).to eq(1)
        expect(result.has_pending_token).to eq(true)
      end

      it "is case-sensitive" do
        # "IF" (uppercase) should not match "if"
        state = initial.with(mark: 0, pos: 2)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "IF",
          arg: 0,
          program: program
        )

        expect(result.pending_token_id).to eq(1) # base_token_id (no match)
      end

      it "does not modify pos or mark" do
        state = initial.with(mark: 1, pos: 5)
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::KEYWORD_LOOKUP,
          state: state,
          input: "xifyz",
          arg: 0,
          program: program
        )

        expect(result.pos).to eq(5)
        expect(result.mark).to eq(1)
      end

      it "raises error when program is nil" do
        expect do
          LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::KEYWORD_LOOKUP,
            state: initial,
            input: "if",
            arg: 0,
            program: nil
          )
        end.to raise_error(ArgumentError, /requires a compiled program/)
      end
    end
  end
end
