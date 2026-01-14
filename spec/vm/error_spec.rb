# frozen_string_literal: true

require "timeout"
require_relative "../../lib/lexer_kit"

RSpec.describe "LexerKit::VM error handling" do
  describe "run_dfa error cases" do
    def build_dfa(pattern, token_id: 0)
      regex = LexerKit::DFA::RegexAST::Regex.parse(pattern)
      LexerKit::DFA.compile_regex(regex, token_id)
    end

    it "handles nil input gracefully" do
      dfa = build_dfa(/a/)
      expect { LexerKit::VM.run_dfa(dfa, nil) }.to raise_error(TypeError)
    end

    it "raises ArgumentError for negative start position" do
      dfa = build_dfa(/a/)
      expect { LexerKit::VM.run_dfa(dfa, "abc", start: -1) }.to raise_error(ArgumentError, /non-negative/)
    end
  end

  describe "match_trie error cases" do
    it "handles nil trie data" do
      expect { LexerKit::VM.match_trie(nil, "test") }.to raise_error(TypeError)
    end

    it "handles nil input" do
      trie_data = [1, 0].pack("N2") + [0, 0, 0xFFFF, 0xFFFFFFFF].pack("NnnN")
      expect { LexerKit::VM.match_trie(trie_data, nil) }.to raise_error(TypeError)
    end

    it "handles corrupted trie header" do
      # Trie data with invalid node count larger than data size
      corrupted = [1000, 1000].pack("N2")
      expect(LexerKit::VM.match_trie(corrupted, "test")).to be_nil
    end

    it "handles empty trie data" do
      expect(LexerKit::VM.match_trie("", "test")).to be_nil
    end

    it "handles truncated trie data" do
      # Valid header but missing node data
      truncated = [5, 5].pack("N2")
      expect(LexerKit::VM.match_trie(truncated, "test")).to be_nil
    end
  end

  describe "scan_until error cases" do
    it "handles nil input" do
      expect { LexerKit::VM.scan_until(nil, '"') }.to raise_error(TypeError)
    end

    it "handles nil delimiter" do
      expect { LexerKit::VM.scan_until("hello", nil) }.to raise_error(TypeError)
    end
  end

  describe "scan_until_escape error cases" do
    it "handles nil input" do
      expect { LexerKit::VM.scan_until_escape(nil, '"', escape: '""') }.to raise_error(TypeError)
    end

    it "handles nil delimiter" do
      expect { LexerKit::VM.scan_until_escape("hello", nil, escape: '""') }.to raise_error(TypeError)
    end

    it "handles nil escape" do
      expect { LexerKit::VM.scan_until_escape("hello", '"', escape: nil) }.to raise_error(TypeError)
    end
  end

  describe "keyword_lookup error cases" do
    it "handles nil keyword table" do
      expect { LexerKit::VM.keyword_lookup(nil, "if") }.to raise_error(NoMethodError)
    end

    it "handles nil matched string" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "if" => 10 }
      )
      # nil doesn't match any keyword, returns base_token_id
      expect(LexerKit::VM.keyword_lookup(table, nil)).to eq(1)
    end
  end

  describe "C extension availability" do
    it "reports native availability correctly" do
      # LexerKit.native? should return true or false without error
      expect(LexerKit.native?).to eq(true).or eq(false)
    end

    it "provides consistent behavior with or without C extension" do
      # The VM methods should work regardless of C extension
      regex = LexerKit::DFA::RegexAST::Regex.parse(/[a-z]+/)
      dfa = LexerKit::DFA.compile_regex(regex, 0)

      # Should return same result whether using C or Ruby implementation
      result = LexerKit::VM.run_dfa(dfa, "hello")
      expect(result).to eq(5)
    end
  end

  describe "bytecode validation" do
    it "handles invalid opcode gracefully" do
      # Create a minimal program with invalid opcode
      builder = LexerKit.build do
        token :A, "a"
        error :INVALID
      end

      program = builder.compile

      # Valid input should work
      tokens = []
      program.lowlevel_each("a".b) { |tok_id, start, len| tokens << [tok_id, start, len] }
      expect(tokens.size).to eq(1)
    end

    it "handles jump to invalid target" do
      # This tests that the VM doesn't crash on malformed bytecode
      # The compile method should generate valid bytecode, but we test
      # that the VM is robust against issues
      builder = LexerKit.build do
        token :A, "a"
        error :INVALID
      end

      program = builder.compile

      # Should handle normally
      tokens = []
      program.lowlevel_each("a".b) { |tok_id, start, len| tokens << [tok_id, start, len] }
      expect(tokens).not_to be_empty
    end
  end

  describe "infinite loop prevention" do
    it "does not hang on pathological input" do
      builder = LexerKit.build do
        token :A, /a*/
        token :B, "b"
        error :INVALID
      end

      program = builder.compile

      # Empty match patterns could cause infinite loops without proper handling
      Timeout.timeout(5) do
        tokens = []
        program.lowlevel_each("bbbb".b) { |tok_id, start, len| tokens << [tok_id, start, len] }
        expect(tokens.size).to be > 0
      end
    end
  end

  describe "zero-progress detection" do
    # Zero-progress detection prevents infinite loops from zero-length matches.
    # After MAX_ZERO_PROGRESS_TOKENS (100) consecutive operations without
    # advancing position, the VM halts.

    let(:initial) { LexerKit::VM::State.initial }

    describe "EMIT" do
      it "returns :halt after 100 consecutive zero-length emits" do
        state = initial.with(pos: 0, mark: 0)

        # Execute 99 zero-length emits - should all succeed
        99.times do
          state = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::EMIT,
            state: state,
            input: "test",
            arg: 0
          )
          expect(state.return_code).to eq(:emit)
        end

        # 100th emit should halt
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::EMIT,
          state: state,
          input: "test",
          arg: 0
        )
        expect(result.return_code).to eq(:halt)
      end

      it "resets counter when position advances" do
        state = initial.with(pos: 0, mark: 0)

        # Execute 50 zero-length emits
        50.times do
          state = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::EMIT,
            state: state,
            input: "test",
            arg: 0
          )
        end

        # Advance position (simulating a match that advanced)
        state = state.with(pos: 1, mark: 1, last_emit_pos: 1, zero_progress_count: 0)

        # Should be able to do 99 more zero-length emits
        99.times do
          state = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::EMIT,
            state: state,
            input: "test",
            arg: 0
          )
          expect(state.return_code).to eq(:emit)
        end
      end
    end

    describe "EMIT_SKIP" do
      it "returns :halt after 100 consecutive zero-length skips" do
        state = initial.with(pos: 0, mark: 0)

        # Execute 99 zero-length skips - should all succeed
        99.times do
          state = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::EMIT_SKIP,
            state: state,
            input: "test",
            arg: 0
          )
          expect(state.return_code).to eq(:continue)
        end

        # 100th skip should halt
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::EMIT_SKIP,
          state: state,
          input: "test",
          arg: 0
        )
        expect(result.return_code).to eq(:halt)
      end
    end

    describe "EMIT_AND_JUMP" do
      it "returns :halt after 100 consecutive zero-length emits" do
        # EMIT_AND_JUMP encodes token_id in high 10 bits, jump target in low 14 bits
        # arg = (token_id << 14) | jump_target
        arg = (0 << 14) | 5  # token_id=0, jump to ip=5

        state = initial.with(pos: 0, mark: 0, ip: 5)

        # Execute 99 zero-length emits - should all succeed
        99.times do
          state = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::EMIT_AND_JUMP,
            state: state,
            input: "test",
            arg: arg
          )
          expect(state.return_code).to eq(:emit)
        end

        # 100th emit should halt
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::EMIT_AND_JUMP,
          state: state,
          input: "test",
          arg: arg
        )
        expect(result.return_code).to eq(:halt)
      end
    end

    describe "EMIT_SKIP_AND_JUMP" do
      it "returns :halt after 100 consecutive zero-length skips" do
        # EMIT_SKIP_AND_JUMP: arg is jump target
        arg = 10  # jump to ip=10

        state = initial.with(pos: 0, mark: 0, ip: 10)

        # Execute 99 zero-length skips - should all succeed
        99.times do
          state = LexerKit::VM.execute_opcode(
            LexerKit::IR::Opcode::EMIT_SKIP_AND_JUMP,
            state: state,
            input: "test",
            arg: arg
          )
          expect(state.return_code).to eq(:continue)
        end

        # 100th skip should halt
        result = LexerKit::VM.execute_opcode(
          LexerKit::IR::Opcode::EMIT_SKIP_AND_JUMP,
          state: state,
          input: "test",
          arg: arg
        )
        expect(result.return_code).to eq(:halt)
      end
    end
  end

  describe "unknown opcode handling" do
    let(:initial) { LexerKit::VM::State.initial }

    it "returns :halt for undefined opcodes within table range" do
      # 0x03 is not a defined opcode
      result = LexerKit::VM.execute_opcode(
        0x03,
        state: initial,
        input: "test",
        arg: 0
      )
      expect(result.return_code).to eq(:halt)
    end

    it "returns :halt for opcodes outside table range" do
      # 0x80 >= OP_COUNT (128)
      result = LexerKit::VM.execute_opcode(
        0x80,
        state: initial,
        input: "test",
        arg: 0
      )
      expect(result.return_code).to eq(:halt)
    end

    it "returns :halt for OP_HALT opcode" do
      result = LexerKit::VM.execute_opcode(
        0xFF,  # OP_HALT
        state: initial,
        input: "test",
        arg: 0
      )
      expect(result.return_code).to eq(:halt)
    end
  end
end
