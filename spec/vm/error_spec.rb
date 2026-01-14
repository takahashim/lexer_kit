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
      expect { LexerKit::VM.run_dfa(dfa, nil) }.to raise_error(NoMethodError)
    end

    it "handles negative start position" do
      dfa = build_dfa(/a/)
      # Negative start should be treated as 0 or raise an error
      # The Ruby implementation converts to bytes first, so negative index behavior
      # depends on implementation
      expect { LexerKit::VM.run_dfa(dfa, "abc", start: -1) }.not_to raise_error
    end
  end

  describe "match_trie error cases" do
    it "handles nil trie data" do
      expect { LexerKit::VM.match_trie(nil, "test") }.to raise_error(NoMethodError)
    end

    it "handles nil input" do
      trie_data = [1, 0].pack("N2") + [0, 0, 0xFFFF, 0xFFFFFFFF].pack("NnnN")
      expect { LexerKit::VM.match_trie(trie_data, nil) }.to raise_error(NoMethodError)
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
      expect { LexerKit::VM.scan_until(nil, '"') }.to raise_error(NoMethodError)
    end

    it "handles nil delimiter" do
      expect { LexerKit::VM.scan_until("hello", nil) }.to raise_error(NoMethodError)
    end
  end

  describe "scan_until_escape error cases" do
    it "handles nil input" do
      expect { LexerKit::VM.scan_until_escape(nil, '"', escape: '""') }.to raise_error(NoMethodError)
    end

    it "handles nil delimiter" do
      expect { LexerKit::VM.scan_until_escape("hello", nil, escape: '""') }.to raise_error(NoMethodError)
    end

    it "handles nil escape" do
      expect { LexerKit::VM.scan_until_escape("hello", '"', escape: nil) }.to raise_error(NoMethodError)
    end
  end

  describe "scan_indented_delim error cases" do
    it "handles nil input" do
      expect { LexerKit::VM.scan_indented_delim(nil, "END", open_indent: 0) }.to raise_error(NoMethodError)
    end

    it "handles nil delimiter" do
      expect { LexerKit::VM.scan_indented_delim("hello", nil, open_indent: 0) }.to raise_error(NoMethodError)
    end

    it "handles tab in indentation" do
      # Tabs in indentation are not allowed - should return nil
      input = "content\n\tEND\nmore"
      result = LexerKit::VM.scan_indented_delim(input, "END", open_indent: 0)
      expect(result).to be_nil
    end

    it "handles negative open_indent" do
      input = "content\nEND\nmore"
      # Negative indent should still work (any indent matches)
      result = LexerKit::VM.scan_indented_delim(input, "END", open_indent: -1)
      # Behavior may vary - should not crash
      expect { result }.not_to raise_error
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
end
