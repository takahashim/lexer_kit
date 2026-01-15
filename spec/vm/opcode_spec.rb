# frozen_string_literal: true

require_relative "../../lib/lexer_kit"
require_relative "../support/opcode_helpers"

# VM Opcode Specification
#
# This file serves as a "living specification" for VM opcode behavior.
# When reimplementing the VM (e.g., in Rust), passing these tests
# guarantees correct opcode implementation.
#
# These tests use table-driven dispatch (always available).
RSpec.describe "VM Opcode Specification" do
  before do
    skip "native extension required" unless LexerKit.native?
  end

  include LexerKit::TestSupport::OpcodeHelpers

  let(:initial) { LexerKit::VM::State.initial }

  # ===========================================================================
  # Position/Mark Operations
  # ===========================================================================
  describe "Position/Mark Operations" do
    describe "MARK" do
      it "sets mark to current pos" do
        state = initial.with(pos: 5, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MARK, state: state, input: "")
        expect(result.mark).to eq(5)
      end

      it "does not change pos" do
        state = initial.with(pos: 5, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MARK, state: state, input: "")
        expect(result.pos).to eq(5)
      end

      it "increments ip" do
        state = initial.with(ip: 10)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MARK, state: state, input: "")
        expect(result.ip).to eq(11)
      end
    end

    describe "RESET_POS" do
      it "resets pos to mark" do
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::RESET_POS, state: state, input: "")
        expect(result.pos).to eq(3)
      end

      it "does not change mark" do
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::RESET_POS, state: state, input: "")
        expect(result.mark).to eq(3)
      end

      it "increments ip" do
        state = initial.with(ip: 5)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::RESET_POS, state: state, input: "")
        expect(result.ip).to eq(6)
      end
    end

    describe "ADVANCE_MATCH" do
      it "advances pos by last_match_len" do
        state = initial.with(pos: 5, last_match_len: 10)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::ADVANCE_MATCH, state: state, input: "")
        expect(result.pos).to eq(15)
      end

      it "handles zero last_match_len" do
        state = initial.with(pos: 5, last_match_len: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::ADVANCE_MATCH, state: state, input: "")
        expect(result.pos).to eq(5)
      end

      it "increments ip" do
        state = initial.with(ip: 2)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::ADVANCE_MATCH, state: state, input: "")
        expect(result.ip).to eq(3)
      end
    end
  end

  # ===========================================================================
  # Best Match Operations
  # ===========================================================================
  describe "Best Match Operations" do
    describe "CLEAR_BEST" do
      it "resets best_match_len to 0" do
        state = initial.with(best_match_len: 10)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::CLEAR_BEST, state: state, input: "")
        expect(result.best_match_len).to eq(0)
      end

      it "resets best_match_order to 0xFFFF" do
        state = initial.with(best_match_order: 5)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::CLEAR_BEST, state: state, input: "")
        expect(result.best_match_order).to eq(0xFFFF)
      end

      it "resets best_match_ip to 0" do
        state = initial.with(best_match_ip: 100)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::CLEAR_BEST, state: state, input: "")
        expect(result.best_match_ip).to eq(0)
      end

      it "increments ip" do
        state = initial.with(ip: 7)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::CLEAR_BEST, state: state, input: "")
        expect(result.ip).to eq(8)
      end
    end

    describe "UPDATE_BEST" do
      context "when last_match is longer than best_match" do
        it "copies last_match to best_match" do
          state = initial.with(
            last_match_len: 10,
            last_match_order: 1,
            last_match_ip: 100,
            best_match_len: 5,
            best_match_order: 0,
            best_match_ip: 50
          )
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::UPDATE_BEST, state: state, input: "")
          expect(result.best_match_len).to eq(10)
          expect(result.best_match_order).to eq(1)
          expect(result.best_match_ip).to eq(100)
        end
      end

      context "when same length but last_match has earlier order" do
        it "copies last_match to best_match" do
          state = initial.with(
            last_match_len: 5,
            last_match_order: 1,
            last_match_ip: 100,
            best_match_len: 5,
            best_match_order: 3,
            best_match_ip: 50
          )
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::UPDATE_BEST, state: state, input: "")
          expect(result.best_match_order).to eq(1)
          expect(result.best_match_ip).to eq(100)
        end
      end

      context "when best_match is longer" do
        it "keeps best_match unchanged" do
          state = initial.with(
            last_match_len: 3,
            last_match_order: 0,
            best_match_len: 10,
            best_match_order: 5,
            best_match_ip: 200
          )
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::UPDATE_BEST, state: state, input: "")
          expect(result.best_match_len).to eq(10)
          expect(result.best_match_order).to eq(5)
          expect(result.best_match_ip).to eq(200)
        end
      end

      context "when same length but best_match has earlier order" do
        it "keeps best_match unchanged" do
          state = initial.with(
            last_match_len: 5,
            last_match_order: 3,
            best_match_len: 5,
            best_match_order: 1,
            best_match_ip: 200
          )
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::UPDATE_BEST, state: state, input: "")
          expect(result.best_match_order).to eq(1)
          expect(result.best_match_ip).to eq(200)
        end
      end

      context "when last_match_len is 0" do
        it "does nothing" do
          state = initial.with(
            last_match_len: 0,
            best_match_len: 5,
            best_match_order: 1,
            best_match_ip: 100
          )
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::UPDATE_BEST, state: state, input: "")
          expect(result.best_match_len).to eq(5)
          expect(result.best_match_order).to eq(1)
          expect(result.best_match_ip).to eq(100)
        end
      end

      it "increments ip" do
        state = initial.with(ip: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::UPDATE_BEST, state: state, input: "")
        expect(result.ip).to eq(4)
      end
    end

    describe "COMMIT_BEST" do
      context "when best_match_len > 0" do
        it "sets pos to mark + best_match_len" do
          state = initial.with(mark: 5, best_match_len: 10)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

          expect(result.pos).to eq(15)
        end

        it "sets ip to best_match_ip" do
          state = initial.with(mark: 0, best_match_len: 5, best_match_ip: 200)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

          expect(result.ip).to eq(200)
        end

        it "does not change mark" do
          state = initial.with(mark: 3, pos: 0, best_match_len: 5, best_match_ip: 50)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

          expect(result.mark).to eq(3)
        end

        it "does not use arg when best match exists" do
          state = initial.with(mark: 0, best_match_len: 10, best_match_ip: 200)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 999)

          expect(result.ip).to eq(200)  # uses best_match_ip, not arg
        end
      end

      context "when best_match_len == 0" do
        it "sets ip to arg (default offset)" do
          state = initial.with(best_match_len: 0, best_match_ip: 200)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

          expect(result.ip).to eq(100)  # uses arg, not best_match_ip
        end

        it "does not change pos" do
          state = initial.with(pos: 5, mark: 2, best_match_len: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

          expect(result.pos).to eq(5)
        end

        it "does not change mark" do
          state = initial.with(mark: 3, best_match_len: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

          expect(result.mark).to eq(3)
        end
      end

      it "handles zero mark and best_match_len" do
        state = initial.with(mark: 0, best_match_len: 5, best_match_ip: 50)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::COMMIT_BEST, state: state, input: "", arg: 100)

        expect(result.pos).to eq(5)
        expect(result.ip).to eq(50)
      end
    end
  end

  # ===========================================================================
  # Match Operations
  # ===========================================================================
  describe "Match Operations" do
    describe "MATCH_RANGE" do
      # arg encoding: (lo << 8) | hi
      context "when byte is within range" do
        it "advances pos by 1" do
          # Range: 'a'.ord (97) to 'z'.ord (122)
          arg = (97 << 8) | 122
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "hello", arg: arg)
          expect(result.pos).to eq(1)
        end

        it "sets failed to false" do
          arg = (97 << 8) | 122
          state = initial.with(pos: 0, failed: true)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "hello", arg: arg)
          expect(result.failed).to eq(false)
        end

        it "sets last_match_len to 1" do
          arg = (97 << 8) | 122
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "hello", arg: arg)
          expect(result.last_match_len).to eq(1)
        end
      end

      context "when byte is outside range" do
        it "does not advance pos" do
          arg = (97 << 8) | 122 # 'a' to 'z'
          state = initial.with(pos: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "123", arg: arg)
          expect(result.pos).to eq(0)
        end

        it "sets failed to true" do
          arg = (97 << 8) | 122
          state = initial.with(pos: 0, failed: false)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "123", arg: arg)
          expect(result.failed).to eq(true)
        end

        it "sets last_match_len to 0" do
          arg = (97 << 8) | 122
          state = initial.with(pos: 0, last_match_len: 5)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "123", arg: arg)
          expect(result.last_match_len).to eq(0)
        end
      end

      context "when at end of input" do
        it "sets failed to true" do
          arg = (97 << 8) | 122
          state = initial.with(pos: 5)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "hello", arg: arg)
          expect(result.failed).to eq(true)
        end
      end

      it "increments ip" do
        arg = (97 << 8) | 122
        state = initial.with(ip: 3, pos: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::MATCH_RANGE, state: state, input: "hello", arg: arg)
        expect(result.ip).to eq(4)
      end
    end

    describe "SET_MATCH_ORDER" do
      it "sets last_match_order from arg" do
        state = initial.with(last_match_order: 0xFFFF)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH_ORDER, state: state, input: "", arg: 5)
        expect(result.last_match_order).to eq(5)
      end

      it "increments ip" do
        state = initial.with(ip: 1)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH_ORDER, state: state, input: "", arg: 0)
        expect(result.ip).to eq(2)
      end
    end

    describe "SET_MATCH_IP" do
      it "sets last_match_ip from arg" do
        state = initial.with(last_match_ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH_IP, state: state, input: "", arg: 100)
        expect(result.last_match_ip).to eq(100)
      end

      it "updates best_match if last_match is better" do
        state = initial.with(
          last_match_len: 10,
          last_match_order: 1,
          best_match_len: 5
        )
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH_IP, state: state, input: "", arg: 200)
        expect(result.best_match_len).to eq(10)
        expect(result.best_match_ip).to eq(200)
      end

      it "resets pos to mark" do
        state = initial.with(pos: 15, mark: 5, last_match_len: 10)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH_IP, state: state, input: "", arg: 100)
        expect(result.pos).to eq(5)
      end

      it "increments ip" do
        state = initial.with(ip: 6)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH_IP, state: state, input: "", arg: 0)
        expect(result.ip).to eq(7)
      end
    end

    describe "SET_MATCH" do
      # arg encoding: encode_arg(high: order, low: action_ip)
      it "sets last_match_order from upper 10 bits" do
        arg = encode_arg(high: 5, low: 100)
        state = initial.with(last_match_order: 0xFFFF, last_match_ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH, state: state, input: "", arg: arg)
        expect(result.last_match_order).to eq(5)
      end

      it "sets last_match_ip from lower 14 bits" do
        arg = encode_arg(high: 5, low: 100)
        state = initial.with(last_match_order: 0xFFFF, last_match_ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH, state: state, input: "", arg: arg)
        expect(result.last_match_ip).to eq(100)
      end

      it "updates best_match if last_match is better" do
        arg = encode_arg(high: 1, low: 200)
        state = initial.with(
          last_match_len: 10,
          best_match_len: 5
        )
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH, state: state, input: "", arg: arg)
        expect(result.best_match_len).to eq(10)
        expect(result.best_match_order).to eq(1)
        expect(result.best_match_ip).to eq(200)
      end

      it "resets pos to mark" do
        arg = encode_arg(high: 1, low: 100)
        state = initial.with(pos: 20, mark: 10, last_match_len: 10)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH, state: state, input: "", arg: arg)
        expect(result.pos).to eq(10)
      end

      it "increments ip" do
        arg = 0
        state = initial.with(ip: 8)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::SET_MATCH, state: state, input: "", arg: arg)
        expect(result.ip).to eq(9)
      end
    end
  end

  # ===========================================================================
  # Branch Operations
  # ===========================================================================
  describe "Branch Operations" do
    describe "JUMP" do
      it "sets ip to arg unconditionally" do
        state = initial.with(ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP, state: state, input: "", arg: 100)
        expect(result.ip).to eq(100)
      end

      it "does not change other state" do
        state = initial.with(pos: 5, mark: 3, failed: true)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP, state: state, input: "", arg: 50)
        expect(result.pos).to eq(5)
        expect(result.mark).to eq(3)
        expect(result.failed).to eq(true)
      end
    end

    describe "JUMP_IF_EOF" do
      context "when at end of input" do
        it "jumps to arg" do
          state = initial.with(pos: 5, ip: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_EOF, state: state, input: "hello", arg: 100)
          expect(result.ip).to eq(100)
        end
      end

      context "when not at end of input" do
        it "increments ip" do
          state = initial.with(pos: 0, ip: 5)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_EOF, state: state, input: "hello", arg: 100)
          expect(result.ip).to eq(6)
        end
      end

      context "when pos equals input length exactly" do
        it "jumps to arg (EOF condition)" do
          state = initial.with(pos: 5, ip: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_EOF, state: state, input: "hello", arg: 200)
          expect(result.ip).to eq(200)
        end
      end
    end

    describe "JUMP_IF_FAIL" do
      context "when failed is true" do
        it "jumps to arg" do
          state = initial.with(failed: true, ip: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_FAIL, state: state, input: "", arg: 100)
          expect(result.ip).to eq(100)
        end

        it "does not clear failed flag" do
          state = initial.with(failed: true)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_FAIL, state: state, input: "", arg: 100)
          expect(result.failed).to eq(true)
        end
      end

      context "when failed is false" do
        it "increments ip" do
          state = initial.with(failed: false, ip: 5)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_FAIL, state: state, input: "", arg: 100)
          expect(result.ip).to eq(6)
        end

        it "does not change failed flag" do
          state = initial.with(failed: false, ip: 0)
          result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::JUMP_IF_FAIL, state: state, input: "", arg: 100)
          expect(result.failed).to eq(false)
        end
      end
    end
  end

  # ===========================================================================
  # Emit Operations
  # ===========================================================================
  describe "Emit Operations" do
    describe "EMIT_SKIP" do
      it "sets mark to current pos" do
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_SKIP, state: state, input: "")
        expect(result.mark).to eq(10)
      end

      it "increments ip" do
        state = initial.with(ip: 4)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_SKIP, state: state, input: "")
        expect(result.ip).to eq(5)
      end
    end

    describe "EMIT" do
      it "outputs token with id from arg" do
        state = initial.with(pos: 5, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "hello", arg: 42)

        expect(result.emitted_token_id).to eq(42)
        expect(result.emitted_start).to eq(0)
        expect(result.emitted_length).to eq(5)
      end

      it "uses pending_token_id if has_pending_token is true" do
        state = initial.with(pos: 5, mark: 0, pending_token_id: 99, has_pending_token: true)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "hello", arg: 42)

        expect(result.emitted_token_id).to eq(99)
        expect(result.has_pending_token).to eq(false)
      end

      it "advances mark to pos after emission" do
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "x" * 20, arg: 1)

        expect(result.mark).to eq(10)
      end

      it "increments ip" do
        state = initial.with(ip: 5, pos: 3, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "abc", arg: 1)

        expect(result.ip).to eq(6)
      end

      it "returns :emit as return_code" do
        state = initial.with(pos: 1, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "a", arg: 1)

        expect(result.return_code).to eq(:emit)
      end

      it "handles zero-length token (mark == pos)" do
        state = initial.with(pos: 5, mark: 5)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "hello", arg: 1)

        expect(result.emitted_length).to eq(0)
      end

      it "responds to emitted? helper" do
        state = initial.with(pos: 1, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT, state: state, input: "a", arg: 1)

        expect(result).to be_emitted
      end
    end

    describe "EMIT_SKIP_AND_JUMP" do
      it "sets mark to pos (EMIT_SKIP behavior)" do
        state = initial.with(pos: 10, mark: 3, ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_SKIP_AND_JUMP, state: state, input: "", arg: 50)
        expect(result.mark).to eq(10)
      end

      it "sets ip to arg (JUMP behavior)" do
        state = initial.with(ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_SKIP_AND_JUMP, state: state, input: "", arg: 50)
        expect(result.ip).to eq(50)
      end

      it "combines both behaviors in one operation" do
        state = initial.with(pos: 15, mark: 5, ip: 10)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_SKIP_AND_JUMP, state: state, input: "", arg: 200)
        expect(result.mark).to eq(15)
        expect(result.ip).to eq(200)
      end
    end

    describe "EMIT_AND_JUMP" do
      # arg encoding: encode_arg(high: token_id, low: jump_target)
      it "emits token with id from upper 10 bits" do
        arg = encode_arg(high: 42, low: 100)
        state = initial.with(pos: 5, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_AND_JUMP, state: state, input: "hello", arg: arg)

        expect(result.emitted_token_id).to eq(42)
      end

      it "jumps to target from lower 14 bits" do
        arg = encode_arg(high: 42, low: 100)
        state = initial.with(pos: 5, mark: 0, ip: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_AND_JUMP, state: state, input: "hello", arg: arg)

        expect(result.ip).to eq(100)
      end

      it "advances mark to pos" do
        arg = encode_arg(high: 1, low: 50)
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_AND_JUMP, state: state, input: "x" * 20, arg: arg)

        expect(result.mark).to eq(10)
      end

      it "returns :emit as return_code" do
        arg = encode_arg(high: 1, low: 50)
        state = initial.with(pos: 1, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_AND_JUMP, state: state, input: "a", arg: arg)

        expect(result.return_code).to eq(:emit)
      end

      it "uses pending_token_id if set" do
        arg = encode_arg(high: 42, low: 100)
        state = initial.with(pos: 5, mark: 0, pending_token_id: 99, has_pending_token: true)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_AND_JUMP, state: state, input: "hello", arg: arg)

        expect(result.emitted_token_id).to eq(99)
      end

      it "outputs correct start and length" do
        arg = encode_arg(high: 1, low: 50)
        state = initial.with(pos: 7, mark: 2)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_AND_JUMP, state: state, input: "x" * 10, arg: arg)

        expect(result.emitted_start).to eq(2)
        expect(result.emitted_length).to eq(5)
      end
    end

    describe "EMIT_ERROR" do
      it "emits error token with id from arg" do
        state = initial.with(pos: 5, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "hello", arg: 99)

        expect(result.emitted_token_id).to eq(99)
        expect(result.emitted_start).to eq(0)
        expect(result.emitted_length).to eq(5)
      end

      it "sets emitted_token_id to arg" do
        state = initial.with(pos: 3, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "abc", arg: 42)

        expect(result.emitted_token_id).to eq(42)
      end

      it "sets emitted_start to mark" do
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "x" * 15, arg: 1)

        expect(result.emitted_start).to eq(3)
      end

      it "sets emitted_length to (pos - mark)" do
        state = initial.with(pos: 8, mark: 2)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "x" * 10, arg: 1)

        expect(result.emitted_length).to eq(6)
      end

      it "returns :emit as return_code" do
        state = initial.with(pos: 1, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "x", arg: 1)

        expect(result.return_code).to eq(:emit)
      end

      it "advances mark to pos after emission" do
        state = initial.with(pos: 10, mark: 3)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "x" * 20, arg: 1)

        expect(result.mark).to eq(10)
      end

      it "increments ip" do
        state = initial.with(ip: 5, pos: 3, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "abc", arg: 1)

        expect(result.ip).to eq(6)
      end

      it "handles zero-length error token (mark == pos)" do
        state = initial.with(pos: 5, mark: 5)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "hello", arg: 1)

        expect(result.emitted_length).to eq(0)
      end

      it "responds to emitted? helper" do
        state = initial.with(pos: 1, mark: 0)
        result = LexerKit::VM.execute_opcode(LexerKit::IR::Opcode::EMIT_ERROR, state: state, input: "x", arg: 1)

        expect(result).to be_emitted
      end
    end
  end
end

# =============================================================================
# Tests that run even in release builds
# =============================================================================

RSpec.describe "LexerKit::VM::State" do
  describe ".initial" do
    it "creates a state with default values" do
      state = LexerKit::VM::State.initial
      expect(state.pos).to eq(0)
      expect(state.mark).to eq(0)
      expect(state.ip).to eq(0)
      expect(state.mode).to eq(0)
      expect(state.mode_sp).to eq(0)
      expect(state.failed).to eq(false)
      expect(state.best_match_len).to eq(0)
      expect(state.best_match_order).to eq(0xFFFF)
    end

    it "creates a mode stack of 64 elements" do
      state = LexerKit::VM::State.initial
      expect(state.mode_stack.size).to eq(64)
      expect(state.mode_stack.all? { |m| m == 0 }).to eq(true)
    end
  end

  describe "#with" do
    it "creates a new state with updated fields" do
      state = LexerKit::VM::State.initial
      new_state = state.with(pos: 10, mark: 5)
      expect(new_state.pos).to eq(10)
      expect(new_state.mark).to eq(5)
      expect(new_state.ip).to eq(0) # unchanged
    end

    it "does not mutate original state" do
      state = LexerKit::VM::State.initial
      state.with(pos: 10)
      expect(state.pos).to eq(0)
    end
  end

  describe ".from_hash" do
    it "creates a state from a hash" do
      hash = {
        pos: 5,
        mark: 3,
        ip: 10,
        mode: 1,
        mode_sp: 2,
        mode_stack: Array.new(64, 0),
        last_match_len: 8,
        last_match_order: 0,
        last_match_ip: 100,
        best_match_len: 8,
        best_match_order: 0,
        best_match_ip: 100,
        failed: false,
        pending_token_id: 0,
        has_pending_token: false,
        last_emit_pos: 0,
        zero_progress_count: 0,
        emitted_token_id: nil,
        emitted_start: nil,
        emitted_length: nil,
        return_code: :continue
      }
      state = LexerKit::VM::State.from_hash(hash)
      expect(state.pos).to eq(5)
      expect(state.mark).to eq(3)
      expect(state.ip).to eq(10)
    end
  end

  describe "#emitted?" do
    it "returns true when emitted_token_id is set" do
      state = LexerKit::VM::State.initial.with(emitted_token_id: 42)
      expect(state).to be_emitted
    end

    it "returns false when emitted_token_id is nil" do
      state = LexerKit::VM::State.initial
      expect(state).not_to be_emitted
    end
  end
end
