# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::DFA::DFAMinimizer do
  def build_dfa(pattern, token_id: 0)
    regex = LexerKit::DFA::RegexAST::Regex.parse(pattern)
    LexerKit::DFA.compile_regex(regex, token_id)
  end

  describe "#minimize" do
    it "produces a DFA that accepts the same language" do
      dfa = build_dfa(/[a-z]+/)

      # Should accept lowercase words
      expect(run_dfa(dfa, "abc")).to be_truthy
      expect(run_dfa(dfa, "xyz")).to be_truthy

      # Should not accept empty or non-matching
      expect(run_dfa(dfa, "")).to be_falsey
      expect(run_dfa(dfa, "123")).to be_falsey
    end

    it "minimizes DFA with equivalent non-accepting states" do
      # Pattern with potential equivalent states
      dfa = build_dfa(/a(bc|bd)/)

      # Should still work correctly
      expect(run_dfa(dfa, "abc")).to be_truthy
      expect(run_dfa(dfa, "abd")).to be_truthy
      expect(run_dfa(dfa, "ab")).to be_falsey
    end

    it "keeps accepting states with different tokens separate" do
      # Build two DFAs for different patterns
      dfa1 = build_dfa(/abc/, token_id: 1)
      dfa2 = build_dfa(/abd/, token_id: 2)

      # They should have correct token IDs
      expect(dfa1.accept_states.values).to include(1)
      expect(dfa2.accept_states.values).to include(2)
    end

    it "handles trivial DFAs with 2 or fewer states" do
      # Single character pattern
      dfa = build_dfa(/a/)

      expect(dfa.state_count).to be >= 2
      expect(run_dfa(dfa, "a")).to be_truthy
      expect(run_dfa(dfa, "b")).to be_falsey
    end

    it "minimizes character class patterns efficiently" do
      dfa = build_dfa(/[0-9]+/)

      # Should have minimal states for digit+
      expect(dfa.state_count).to be <= 4
      expect(run_dfa(dfa, "123")).to be_truthy
      expect(run_dfa(dfa, "abc")).to be_falsey
    end
  end

  private

  def run_dfa(dfa, input)
    state = 1 # Start state
    input.each_byte do |byte|
      state = dfa.transition(state, byte)
      return false if state.zero?
    end
    dfa.accept(state)
  end
end
