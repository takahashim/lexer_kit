# frozen_string_literal: true

require_relative "../../lib/lexer_kit"

RSpec.describe LexerKit::VM do
  describe ".run_dfa" do
    def build_dfa(pattern, token_id: 0)
      regex = LexerKit::DFA::RegexAST::Regex.parse(pattern)
      LexerKit::DFA.compile_regex(regex, token_id)
    end

    it "returns match length for simple patterns" do
      dfa = build_dfa(/[a-z]+/)
      expect(LexerKit::VM.run_dfa(dfa, "hello")).to eq(5)
    end

    it "returns match length up to non-matching character" do
      dfa = build_dfa(/[a-z]+/)
      expect(LexerKit::VM.run_dfa(dfa, "hello123")).to eq(5)
    end

    it "returns nil when no match at start" do
      dfa = build_dfa(/[a-z]+/)
      expect(LexerKit::VM.run_dfa(dfa, "123hello")).to be_nil
    end

    it "returns nil for empty input" do
      dfa = build_dfa(/[a-z]+/)
      expect(LexerKit::VM.run_dfa(dfa, "")).to be_nil
    end

    it "respects start parameter" do
      dfa = build_dfa(/[a-z]+/)
      expect(LexerKit::VM.run_dfa(dfa, "123hello", start: 3)).to eq(5)
    end

    it "matches digit patterns" do
      dfa = build_dfa(/[0-9]+/)
      expect(LexerKit::VM.run_dfa(dfa, "12345abc")).to eq(5)
    end

    it "matches complex patterns" do
      dfa = build_dfa(/[a-zA-Z_][a-zA-Z0-9_]*/)
      expect(LexerKit::VM.run_dfa(dfa, "foo_bar123 rest")).to eq(10)
    end

    it "matches single character" do
      dfa = build_dfa(/a/)
      expect(LexerKit::VM.run_dfa(dfa, "abc")).to eq(1)
    end

    it "matches optional patterns" do
      dfa = build_dfa(/ab?c/)
      expect(LexerKit::VM.run_dfa(dfa, "ac")).to eq(2)
      expect(LexerKit::VM.run_dfa(dfa, "abc")).to eq(3)
    end

    it "matches alternation patterns" do
      dfa = build_dfa(/foo|bar/)
      expect(LexerKit::VM.run_dfa(dfa, "foo")).to eq(3)
      expect(LexerKit::VM.run_dfa(dfa, "bar")).to eq(3)
      expect(LexerKit::VM.run_dfa(dfa, "baz")).to be_nil
    end
  end

  describe ".match_trie" do
    def build_trie(literals)
      # Build a simple trie structure for testing
      # Format: [4B node_count][4B edge_count][nodes...][edges...]
      # Node: [4B edge_start][2B edge_len][2B order][4B action]
      # Edge: [1B byte][4B child_idx]

      nodes = [{ edges: [], order: 0xFFFF, action: 0xFFFFFFFF }] # root
      edges = []

      literals.each_with_index do |(literal, action_ip), order|
        node_idx = 0
        literal.each_byte.with_index do |byte, i|
          # Find existing edge
          existing_edge = nodes[node_idx][:edges].find { |e| e[:byte] == byte }
          if existing_edge
            node_idx = existing_edge[:child]
          else
            # Create new node
            child_idx = nodes.size
            nodes << { edges: [], order: 0xFFFF, action: 0xFFFFFFFF }
            nodes[node_idx][:edges] << { byte: byte, child: child_idx }
            node_idx = child_idx
          end

          # Mark accepting state at end of literal
          if i == literal.bytesize - 1
            nodes[node_idx][:order] = order
            nodes[node_idx][:action] = action_ip
          end
        end
      end

      # Serialize
      edge_offset = 0
      serialized_nodes = nodes.map do |node|
        result = {
          edge_start: edge_offset,
          edge_len: node[:edges].size,
          order: node[:order],
          action: node[:action]
        }
        edge_offset += node[:edges].size
        result
      end

      serialized_edges = nodes.flat_map { |n| n[:edges] }

      # Pack binary data
      data = [nodes.size, serialized_edges.size].pack("N2")
      serialized_nodes.each do |n|
        data << [n[:edge_start], n[:edge_len], n[:order], n[:action]].pack("NnnN")
      end
      serialized_edges.each do |e|
        data << [e[:byte]].pack("C")
        data << [e[:child]].pack("N")
      end

      data
    end

    it "matches single literal" do
      trie = build_trie([["if", 100]])
      result = LexerKit::VM.match_trie(trie, "if x")
      expect(result).not_to be_nil
      expect(result[:length]).to eq(2)
      expect(result[:action_ip]).to eq(100)
    end

    it "returns longest match" do
      trie = build_trie([["if", 100], ["else", 101], ["elseif", 102]])
      result = LexerKit::VM.match_trie(trie, "elseif x")
      expect(result[:length]).to eq(6)
      expect(result[:action_ip]).to eq(102)
    end

    it "prefers earlier definition order for same length" do
      trie = build_trie([["ab", 100], ["ac", 101]])

      result1 = LexerKit::VM.match_trie(trie, "ab")
      expect(result1[:length]).to eq(2)
      expect(result1[:order]).to eq(0)

      result2 = LexerKit::VM.match_trie(trie, "ac")
      expect(result2[:length]).to eq(2)
      expect(result2[:order]).to eq(1)
    end

    it "returns nil for no match" do
      trie = build_trie([["if", 100]])
      expect(LexerKit::VM.match_trie(trie, "xyz")).to be_nil
    end

    it "returns nil for empty input" do
      trie = build_trie([["if", 100]])
      expect(LexerKit::VM.match_trie(trie, "")).to be_nil
    end

    it "respects start parameter" do
      trie = build_trie([["if", 100]])
      result = LexerKit::VM.match_trie(trie, "x if y", start: 2)
      expect(result).not_to be_nil
      expect(result[:length]).to eq(2)
    end
  end

  describe ".scan_until" do
    it "finds delimiter position" do
      expect(LexerKit::VM.scan_until('hello"world', '"')).to eq(5)
    end

    it "returns nil when delimiter not found" do
      expect(LexerKit::VM.scan_until("hello world", '"')).to be_nil
    end

    it "finds multi-byte delimiter" do
      expect(LexerKit::VM.scan_until("hello]]world", "]]")).to eq(5)
    end

    it "returns 0 when delimiter is at start" do
      expect(LexerKit::VM.scan_until('"hello', '"')).to eq(0)
    end

    it "respects start parameter" do
      expect(LexerKit::VM.scan_until('a"b"c', '"', start: 2)).to eq(3)
    end

    it "handles empty delimiter" do
      # Empty delimiter behavior: C implementation returns input length (no delimiter to find)
      result = LexerKit::VM.scan_until("hello", "", start: 0)
      # Ruby fallback returns end of string (5), C returns len (5) - both mean "not found"
      # We expect either nil or the length to indicate "scan to end"
      expect(result).to satisfy { |v| v.nil? || v == 5 }
    end

    it "handles empty input" do
      expect(LexerKit::VM.scan_until("", '"')).to be_nil
    end

    it "handles delimiter at end" do
      expect(LexerKit::VM.scan_until('hello"', '"')).to eq(5)
    end
  end

  describe ".scan_until_escape" do
    # Note: The escape mechanism checks if the escape sequence matches AT the
    # delimiter position. This works for doubled-character escapes like "" or ''.
    # Traditional backslash escaping (where \ precedes ") is NOT supported by
    # this mechanism - use different delimiter/escape patterns.

    it "finds unescaped delimiter" do
      result = LexerKit::VM.scan_until_escape('hello"world', '"', escape: '""')
      expect(result).to eq(5)
    end

    it "skips doubled-quote escape" do
      # Input: hello""world"end
      # The "" at position 5-6 is the escape, skipped
      # The " at position 12 is the unescaped delimiter
      result = LexerKit::VM.scan_until_escape('hello""world"end', '"', escape: '""')
      expect(result).to eq(12)
    end

    it "handles multiple doubled escapes" do
      # Input: a""b""c"d
      # "" at position 1-2, skipped
      # "" at position 4-5, skipped
      # " at position 7 is unescaped
      result = LexerKit::VM.scan_until_escape('a""b""c"d', '"', escape: '""')
      expect(result).to eq(7)
    end

    it "returns nil when no unescaped delimiter found" do
      # Input: hello""world (no single " at end)
      result = LexerKit::VM.scan_until_escape('hello""world', '"', escape: '""')
      expect(result).to be_nil
    end

    it "handles multi-char delimiter with escape" do
      # Delimiter: ]]
      # Escape: ]]]  (triple bracket escapes double)
      result = LexerKit::VM.scan_until_escape("text]]]more]]end", "]]", escape: "]]]")
      expect(result).to eq(11)
    end

    it "respects start parameter" do
      # Input: x"a""b"c, start at 2
      # " at position 2 is before start, ignored
      # "" at position 3-4 is escape, skipped
      # " at position 6 is unescaped
      result = LexerKit::VM.scan_until_escape('x"a""b"c', '"', escape: '""', start: 2)
      expect(result).to eq(6)
    end
  end

  describe ".keyword_lookup" do
    it "returns keyword token ID when found" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "if" => 10, "else" => 11, "while" => 12 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "if")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "else")).to eq(11)
      expect(LexerKit::VM.keyword_lookup(table, "while")).to eq(12)
    end

    it "returns base_token_id when not found" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "if" => 10 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "foo")).to eq(1)
      expect(LexerKit::VM.keyword_lookup(table, "bar")).to eq(1)
    end

    it "handles empty keyword table" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 5,
        keywords: {}
      )
      expect(LexerKit::VM.keyword_lookup(table, "any")).to eq(5)
    end

    it "matches exact strings only" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "if" => 10 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "if")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "iffy")).to eq(1)
      expect(LexerKit::VM.keyword_lookup(table, "i")).to eq(1)
    end

    it "handles unicode keywords" do
      table = LexerKit::IR::KeywordTable.new(
        base_token_id: 1,
        keywords: { "もし" => 10, "なら" => 11 }
      )
      expect(LexerKit::VM.keyword_lookup(table, "もし")).to eq(10)
      expect(LexerKit::VM.keyword_lookup(table, "なら")).to eq(11)
      expect(LexerKit::VM.keyword_lookup(table, "その他")).to eq(1)
    end
  end
end
