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
  include LexerKit::TestSupport::OpcodeHelpers

  let(:initial) { LexerKit::VM::State.initial }

  # ===========================================================================
  # Literal Match Operations
  # ===========================================================================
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
        expect {
          LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL,
            state: initial,
            input: "hello",
            arg: 0,
            program: nil
          )
        }.to raise_error(ArgumentError, /requires a compiled program/)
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
        expect {
          LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::MATCH_LITERAL_OR_JUMP,
            state: initial,
            input: "hello",
            arg: 0,
            program: nil
          )
        }.to raise_error(ArgumentError, /requires a compiled program/)
      end
    end
  end
end
