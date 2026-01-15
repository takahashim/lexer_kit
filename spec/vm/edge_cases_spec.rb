# frozen_string_literal: true

require_relative "../../lib/lexer_kit"

RSpec.describe "LexerKit::VM edge cases" do
  before do
    skip "native extension required" unless LexerKit.native?
  end

  describe "run_dfa edge cases" do
    def build_dfa(pattern, token_id: 0)
      regex = LexerKit::DFA::RegexAST::Regex.parse(pattern)
      LexerKit::DFA.compile_regex(regex, token_id)
    end

    it "handles single byte input" do
      dfa = build_dfa(/a/)
      expect(LexerKit::VM.run_dfa(dfa, "a")).to eq(1)
      expect(LexerKit::VM.run_dfa(dfa, "b")).to be_nil
    end

    it "returns 0 for zero-length match on empty input" do
      dfa = build_dfa(/a*/)
      # a* can match zero characters - returns 0 for zero-length match
      result = LexerKit::VM.run_dfa(dfa, "")
      expect(result).to eq(0)
    end

    it "returns nil for no match on empty input" do
      dfa = build_dfa(/a+/)
      # a+ requires at least one character - returns nil for no match
      result = LexerKit::VM.run_dfa(dfa, "")
      expect(result).to be_nil
    end

    it "handles start position at end of input" do
      dfa = build_dfa(/a/)
      expect(LexerKit::VM.run_dfa(dfa, "abc", start: 3)).to be_nil
    end

    it "handles start position beyond input length" do
      dfa = build_dfa(/a/)
      expect(LexerKit::VM.run_dfa(dfa, "abc", start: 10)).to be_nil
    end

    it "handles large input" do
      dfa = build_dfa(/[a-z]+/)
      large_input = "a" * 100_000
      expect(LexerKit::VM.run_dfa(dfa, large_input)).to eq(100_000)
    end

    it "handles pattern with all byte values" do
      dfa = build_dfa(Regexp.new("[\x00-\xff]+".b))
      input = (0..255).map { |i| i.chr("BINARY") }.join
      expect(LexerKit::VM.run_dfa(dfa, input)).to eq(256)
    end

    it "handles binary input" do
      dfa = build_dfa(Regexp.new("[\x00-\x1f]+".b))
      input = "\x00\x01\x02\x03\x04".b
      expect(LexerKit::VM.run_dfa(dfa, input)).to eq(5)
    end
  end

  describe "match_trie edge cases" do
    def build_trie(literals)
      LexerKit::Trie.build(literals)
    end

    it "handles empty input" do
      trie = build_trie([["a", 100]])
      expect(LexerKit::VM.match_trie(trie, "")).to be_nil
    end

    it "handles single byte literals" do
      trie = build_trie([["+", 100], ["-", 101]])
      expect(LexerKit::VM.match_trie(trie, "+")[:length]).to eq(1)
      expect(LexerKit::VM.match_trie(trie, "-")[:length]).to eq(1)
    end

    it "handles very long literals" do
      long_lit = "a" * 100
      trie = build_trie([[long_lit, 100]])
      result = LexerKit::VM.match_trie(trie, long_lit)
      expect(result[:length]).to eq(100)
    end

    it "handles partial match returning best prefix" do
      trie = build_trie([["abc", 100], ["ab", 101]])
      result = LexerKit::VM.match_trie(trie, "abx")
      expect(result[:length]).to eq(2)
      expect(result[:action_ip]).to eq(101)
    end

    it "handles truncated trie data gracefully" do
      # Invalid trie data (too short)
      expect(LexerKit::VM.match_trie("abc", "test")).to be_nil
      expect(LexerKit::VM.match_trie("", "test")).to be_nil
    end

    it "handles binary literals" do
      trie = build_trie([["\x00\x01", 100]])
      result = LexerKit::VM.match_trie(trie, "\x00\x01\x02")
      expect(result[:length]).to eq(2)
    end
  end

  describe "scan_until edge cases" do
    it "handles single character input" do
      expect(LexerKit::VM.scan_until('"', '"')).to eq(0)
      expect(LexerKit::VM.scan_until("a", '"')).to be_nil
    end

    it "handles delimiter same as input" do
      expect(LexerKit::VM.scan_until("aaa", "aaa")).to eq(0)
    end

    it "handles delimiter longer than input" do
      expect(LexerKit::VM.scan_until("ab", "abc")).to be_nil
    end

    it "handles repeated delimiters" do
      # Returns first occurrence
      expect(LexerKit::VM.scan_until('a"b"c"d', '"')).to eq(1)
    end

    it "handles start at last character" do
      expect(LexerKit::VM.scan_until('abc"', '"', start: 3)).to eq(3)
    end

    it "handles binary delimiter" do
      expect(LexerKit::VM.scan_until("abc\x00def", "\x00")).to eq(3)
    end
  end

  describe "scan_until_escape edge cases" do
    it "handles empty input" do
      expect(LexerKit::VM.scan_until_escape("", '"', escape: '""')).to be_nil
    end

    it "handles escape at very end" do
      # Input ends with escape sequence - no delimiter found
      expect(LexerKit::VM.scan_until_escape('hello""', '"', escape: '""')).to be_nil
    end

    it "handles consecutive escapes" do
      # """" = two escapes (each ""), all 4 chars are consumed
      # Then "x comes after - the " at position 4 is unescaped
      # Wait: '""""x' is 5 chars: " " " " x
      # First "" at 0-1 is escape, skip to 2
      # "" at 2-3 is escape, skip to 4
      # At 4 there's no ", there's x. So we find no delimiter.
      result = LexerKit::VM.scan_until_escape('""""x', '"', escape: '""')
      expect(result).to be_nil

      # With an actual unescaped delimiter at end:
      result2 = LexerKit::VM.scan_until_escape('""""x"', '"', escape: '""')
      expect(result2).to eq(5)
    end

    it "handles delimiter at start" do
      expect(LexerKit::VM.scan_until_escape('"rest', '"', escape: '""')).to eq(0)
    end

    it "handles escape at start" do
      # Escape at start, then delimiter
      result = LexerKit::VM.scan_until_escape('""rest"end', '"', escape: '""')
      expect(result).to eq(6)
    end
  end

  describe "keyword_lookup edge cases" do
    it "handles empty matched string" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "if" => 10 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "")).to eq(1)
    end

    it "handles very long keyword" do
      long_keyword = "a" * 1000
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { long_keyword => 10 }
      )
      expect(LexerKit::VM.keyword_lookup(table, long_keyword)).to eq(10)
    end

    it "handles large keyword table" do
      keywords = (1..1000).to_h { |i| ["keyword#{i}", i + 100] }
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: keywords
      )
      expect(LexerKit::VM.keyword_lookup(table, "keyword500")).to eq(600)
      expect(LexerKit::VM.keyword_lookup(table, "notfound")).to eq(1)
    end

    it "handles case sensitivity" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "IF" => 10 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "IF")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "if")).to eq(1)
      expect(LexerKit::VM.keyword_lookup(table, "If")).to eq(1)
    end

    it "handles special characters in keywords" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "<<" => 10, ">>" => 11, "&&" => 12 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "<<")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, ">>")).to eq(11)
      expect(LexerKit::VM.keyword_lookup(table, "&&")).to eq(12)
    end
  end

  describe "mode stack limits" do
    it "handles deep mode stack (up to 64 levels)" do
      builder = LexerKit.build do
        mode :default do
          token :OPEN, "{", push: :level1
        end

        # Create 63 nested modes (level1 to level63)
        # Each mode pushes to the next level
        63.times do |i|
          mode "level#{i + 1}".to_sym do
            token :CLOSE, "}", pop: true
            token :CONTENT, /[^{}]+/
            if i < 62
              token :OPEN, "{", push: "level#{i + 2}".to_sym
            end
          end
        end

        error :INVALID
      end

      program = builder.compile

      # Test with 10 nested levels (well within the 64 limit)
      input = "{" * 10 + "x" + "}" * 10
      tokens = []
      program.lowlevel_each(input.b) { |tok_id, start, len| tokens << [tok_id, start, len] }

      # Should successfully lex without stack overflow
      expect(tokens.size).to be > 0
    end
  end
end
