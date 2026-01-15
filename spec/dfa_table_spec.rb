# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::IR::DFATable do
  # Helper to build DFA from regex pattern
  def build_simple_dfa(pattern, token_id: 0)
    regex = LexerKit::DFA::RegexAST::Regex.parse(pattern)
    LexerKit::DFA.compile_regex(regex, token_id)
  end

  # Helper to test if two DFAs accept the same language
  def test_dfa_equivalence(dfa1, dfa2)
    test_strings = [
      "", "a", "abc", "xyz", "123",
      "a" * 100, "\x00", "\xFF"
    ]

    test_strings.all? do |str|
      LexerKit::VM.run_dfa(dfa1, str) == LexerKit::VM.run_dfa(dfa2, str)
    end
  end

  describe "constants" do
    it "defines DEAD_STATE as 0 (matches C DFA_DEAD_STATE)" do
      expect(LexerKit::IR::DFATable::DEAD_STATE).to eq(0)
    end

    it "defines NO_ACCEPT as 0xFFFF (matches C DFA_NO_ACCEPT)" do
      expect(LexerKit::IR::DFATable::NO_ACCEPT).to eq(0xFFFF)
    end

    it "uses DEAD_STATE to indicate failed transitions" do
      dfa = build_simple_dfa(/abc/)
      state = dfa.transition(1, "x".ord) # Start state, non-matching byte
      expect(state).to eq(LexerKit::IR::DFATable::DEAD_STATE)
    end
  end

  describe "#initialize" do
    it "creates DFATable with required parameters" do
      dfa = LexerKit::IR::DFATable.new(
        state_count: 3,
        byte_class: Array.new(256, 0),
        transitions: [0, 0, 0], # 3 states × 1 class
        accept_states: { 2 => 10 }
      )

      expect(dfa.state_count).to eq(3)
      expect(dfa.byte_class.size).to eq(256)
      expect(dfa.class_count).to eq(1) # Derived from byte_class.max + 1
      expect(dfa.accept_states).to eq({ 2 => 10 })
    end

    it "freezes arrays to prevent mutation" do
      dfa = build_simple_dfa(/a/)
      expect(dfa.byte_class).to be_frozen
      expect(dfa.transitions).to be_frozen
      expect(dfa.accept_states).to be_frozen
    end

    it "computes class_count from byte_class maximum value" do
      # If byte_class has values [0, 0, 1, 1, 2], max=2, class_count=3
      byte_class = Array.new(256, 0)
      byte_class[100] = 1
      byte_class[200] = 2

      dfa = LexerKit::IR::DFATable.new(
        state_count: 2,
        byte_class: byte_class,
        transitions: Array.new(2 * 3, 0), # 2 states × 3 classes
        accept_states: {}
      )

      expect(dfa.class_count).to eq(3)
    end
  end

  describe "#transition" do
    context "simple literal pattern" do
      let(:dfa) { build_simple_dfa(/abc/) }

      it "follows transitions for matching bytes" do
        state = 1 # Start state
        state = dfa.transition(state, "a".ord)
        expect(state).not_to eq(0) # Not dead state

        state = dfa.transition(state, "b".ord)
        expect(state).not_to eq(0)

        state = dfa.transition(state, "c".ord)
        expect(state).not_to eq(0)
        expect(dfa.accept(state)).to eq(0) # Accepting state for token 0
      end

      it "returns DEAD_STATE for non-matching bytes" do
        state = 1
        state = dfa.transition(state, "x".ord)
        expect(state).to eq(LexerKit::IR::DFATable::DEAD_STATE)
      end

      it "remains in DEAD_STATE once reached" do
        state = 1
        state = dfa.transition(state, "x".ord)
        expect(state).to eq(0)

        # Any further transitions from DEAD_STATE stay dead
        state = dfa.transition(state, "a".ord)
        expect(state).to eq(0)
      end
    end

    context "byte class compression" do
      it "maps equivalent bytes to same class" do
        dfa = build_simple_dfa(/[0-9]+/)

        # All digits should map to same byte class
        digit_classes = ("0".."9").map { |d| dfa.byte_class[d.ord] }.uniq
        expect(digit_classes.size).to eq(1)

        # Non-digits should map to different class
        non_digit_class = dfa.byte_class["a".ord]
        expect(digit_classes).not_to include(non_digit_class)
      end

      it "uses byte class for transition indexing" do
        # Formula: transitions[state * class_count + byte_class[byte]]
        dfa = build_simple_dfa(/a/)

        byte = "a".ord
        cls = dfa.byte_class[byte]
        expected_index = (1 * dfa.class_count) + cls

        # Verify internal structure matches formula
        expect(dfa.transition(1, byte)).to eq(dfa.transitions[expected_index])
      end
    end

    context "boundary conditions" do
      let(:dfa) { build_simple_dfa(Regexp.new("[\x00-\xff]".b)) } # Matches any byte

      it "handles byte value 0x00 (null byte)" do
        state = dfa.transition(1, 0x00)
        expect(state).not_to eq(0)
        expect(dfa.accept(state)).not_to be_nil
      end

      it "handles byte value 0xFF (max byte)" do
        state = dfa.transition(1, 0xFF)
        expect(state).not_to eq(0)
        expect(dfa.accept(state)).not_to be_nil
      end

      it "processes all byte values 0x00-0xFF" do
        (0..255).each do |byte|
          state = dfa.transition(1, byte)
          expect(state).not_to eq(0), "Expected byte #{byte} to match"
        end
      end
    end
  end

  describe "#accept" do
    it "returns token_id for accepting states" do
      dfa = build_simple_dfa(/abc/, token_id: 42)

      state = 1
      "abc".each_byte { |b| state = dfa.transition(state, b) }

      expect(dfa.accept(state)).to eq(42)
    end

    it "returns nil for non-accepting states" do
      dfa = build_simple_dfa(/abc/)

      # After matching "ab" (incomplete)
      state = 1
      "ab".each_byte { |b| state = dfa.transition(state, b) }

      expect(dfa.accept(state)).to be_nil
    end

    it "returns nil for DEAD_STATE" do
      dfa = build_simple_dfa(/abc/)
      expect(dfa.accept(0)).to be_nil
    end

    it "returns nil for start state (non-accepting)" do
      dfa = build_simple_dfa(/abc/)
      expect(dfa.accept(1)).to be_nil
    end

    context "multiple accept states with different tokens" do
      it "preserves token_id for each accepting state" do
        # This would be from a multi-token DFA (not typical for compile_regex)
        dfa = LexerKit::IR::DFATable.new(
          state_count: 4,
          byte_class: Array.new(256, 0),
          transitions: Array.new(4, 0),
          accept_states: { 1 => 10, 2 => 20, 3 => 30 }
        )

        expect(dfa.accept(1)).to eq(10)
        expect(dfa.accept(2)).to eq(20)
        expect(dfa.accept(3)).to eq(30)
      end
    end
  end

  describe "binary serialization" do
    describe "#to_binary" do
      it "encodes to ASCII-8BIT binary string" do
        dfa = build_simple_dfa(/abc/)
        binary = dfa.to_binary

        expect(binary).to be_a(String)
        expect(binary.encoding).to eq(Encoding::ASCII_8BIT)
      end

      it "includes state_count and class_count in header" do
        dfa = build_simple_dfa(/abc/)
        binary = dfa.to_binary

        # First 4 bytes: state_count (u16), class_count (u16)
        state_count, class_count = binary.byteslice(0, 4).unpack("S>S>")
        expect(state_count).to eq(dfa.state_count)
        expect(class_count).to eq(dfa.class_count)
      end

      it "includes 256-byte byte_class table" do
        dfa = build_simple_dfa(/[a-z]/)
        binary = dfa.to_binary

        # Bytes 4-259: byte_class array
        byte_class = binary.byteslice(4, 256).unpack("C256")
        expect(byte_class).to eq(dfa.byte_class)
      end
    end

    describe ".from_binary" do
      it "decodes binary back to equivalent DFATable" do
        original = build_simple_dfa(/[a-z]+/)
        binary = original.to_binary

        decoded, _bytes_consumed = LexerKit::IR::DFATable.from_binary(binary)

        expect(decoded.state_count).to eq(original.state_count)
        expect(decoded.byte_class).to eq(original.byte_class)
        expect(decoded.transitions).to eq(original.transitions)
        expect(decoded.accept_states).to eq(original.accept_states)
      end

      it "returns number of bytes consumed" do
        dfa = build_simple_dfa(/abc/)
        binary = dfa.to_binary

        _decoded, bytes_consumed = LexerKit::IR::DFATable.from_binary(binary)
        expect(bytes_consumed).to eq(binary.bytesize)
      end

      it "allows extra trailing data" do
        dfa = build_simple_dfa(/abc/)
        binary = "#{dfa.to_binary}EXTRA_DATA"

        decoded, bytes_consumed = LexerKit::IR::DFATable.from_binary(binary)

        expect(bytes_consumed).to eq(dfa.to_binary.bytesize)
        expect(decoded.state_count).to eq(dfa.state_count)
      end
    end

    describe "round-trip encoding" do
      it "preserves all data through encode/decode cycle" do
        patterns = [
          /abc/,
          /[a-z]+/,
          /[0-9]+/,
          /foo|bar/,
          /a(bc)?d/
        ]

        patterns.each do |pattern|
          original = build_simple_dfa(pattern)
          binary = original.to_binary
          decoded, _bytes = LexerKit::IR::DFATable.from_binary(binary)

          # Verify decoded DFA behaves identically
          expect(test_dfa_equivalence(original, decoded)).to be true
        end
      end
    end
  end

  describe "#to_native_format" do
    it "returns hash with required C extension fields" do
      dfa = build_simple_dfa(/abc/)
      native = dfa.to_native_format

      expect(native).to be_a(Hash)
      expect(native.keys).to contain_exactly(
        :state_count, :class_count, :byte_class, :transitions, :accept_tokens
      )
    end

    it "converts byte_class to packed binary string" do
      dfa = build_simple_dfa(/[a-z]/)
      native = dfa.to_native_format

      expect(native[:byte_class]).to be_a(String)
      expect(native[:byte_class].encoding).to eq(Encoding::ASCII_8BIT)
      expect(native[:byte_class].bytesize).to eq(256)

      # Should unpack to same values
      unpacked = native[:byte_class].unpack("C*")
      expect(unpacked).to eq(dfa.byte_class)
    end

    it "converts transitions to packed u16 array" do
      dfa = build_simple_dfa(/abc/)
      native = dfa.to_native_format

      expect(native[:transitions]).to be_a(String)
      expect(native[:transitions].encoding).to eq(Encoding::ASCII_8BIT)

      # Should unpack to same values
      unpacked = native[:transitions].unpack("S>*")
      expect(unpacked).to eq(dfa.transitions)
    end

    it "creates dense accept_tokens array with NO_ACCEPT for non-accepting states" do
      dfa = build_simple_dfa(/abc/, token_id: 42)
      native = dfa.to_native_format

      # accept_tokens is dense array: accept_tokens[state] = token_id
      accept_tokens = native[:accept_tokens].unpack("S>*")

      expect(accept_tokens.size).to eq(dfa.state_count)

      # Non-accepting states should have NO_ACCEPT
      non_accepting_values = accept_tokens.select { |t| t == LexerKit::IR::DFATable::NO_ACCEPT }
      expect(non_accepting_values).not_to be_empty

      # Accepting states should have correct token_id
      dfa.accept_states.each do |state, token_id|
        expect(accept_tokens[state]).to eq(token_id)
      end
    end

    it "enables O(1) accept lookup in C code" do
      # The native format converts Hash (O(1) average) to Array (O(1) guaranteed)
      dfa = build_simple_dfa(/[a-z]+/, token_id: 5)
      native = dfa.to_native_format

      accept_tokens = native[:accept_tokens].unpack("S>*")

      # Find an accepting state
      accepting_state = dfa.accept_states.keys.first

      # Direct array access in C: accept_tokens[state]
      expect(accept_tokens[accepting_state]).to eq(5)
    end
  end

  # VM execution and complex patterns: While these tests involve VM integration
  # and regex compilation (not pure DFATable unit tests), they serve as "living
  # documentation" showing how DFATable is used in practice. This provides
  # valuable reference examples for users.
  describe "VM execution" do
    describe "LexerKit::VM.run_dfa integration" do
      it "matches simple patterns" do
        dfa = build_simple_dfa(/hello/)

        expect(LexerKit::VM.run_dfa(dfa, "hello")).to eq(5)
        expect(LexerKit::VM.run_dfa(dfa, "hello world")).to eq(5)
        expect(LexerKit::VM.run_dfa(dfa, "goodbye")).to be_nil
      end

      it "returns longest match for quantified patterns" do
        dfa = build_simple_dfa(/[a-z]+/)

        expect(LexerKit::VM.run_dfa(dfa, "abc")).to eq(3)
        expect(LexerKit::VM.run_dfa(dfa, "abc123")).to eq(3) # Stops at non-matching
      end

      it "respects start parameter" do
        dfa = build_simple_dfa(/[a-z]+/)

        expect(LexerKit::VM.run_dfa(dfa, "123abc", start: 0)).to be_nil
        expect(LexerKit::VM.run_dfa(dfa, "123abc", start: 3)).to eq(3)
      end

      it "handles empty input" do
        dfa = build_simple_dfa(/[a-z]+/)
        expect(LexerKit::VM.run_dfa(dfa, "")).to be_nil
      end

      it "handles patterns that match empty string" do
        dfa = build_simple_dfa(/a*/) # Zero or more 'a'

        # Should match zero-length at start
        result = LexerKit::VM.run_dfa(dfa, "bbb")
        expect(result).to eq(0)
      end
    end

    describe "manual state walking (low-level API)" do
      it "demonstrates state-by-state execution" do
        dfa = build_simple_dfa(/[a-z]+/)

        state = 1 # Start state
        last_accepting = nil
        match_length = 0

        "hello123".each_byte do |byte|
          state = dfa.transition(state, byte)
          break if state == 0

          match_length += 1
          token = dfa.accept(state)
          last_accepting = match_length if token
        end

        expect(last_accepting).to eq(5) # Matched "hello"
      end

      it "shows DEAD_STATE behavior in state walking" do
        dfa = build_simple_dfa(/abc/)

        state = 1
        state = dfa.transition(state, "a".ord)
        expect(state).not_to eq(0)

        state = dfa.transition(state, "x".ord) # Wrong byte
        expect(state).to eq(0) # DEAD_STATE

        # Once dead, stays dead
        state = dfa.transition(state, "b".ord)
        expect(state).to eq(0)
      end
    end
  end

  describe "complex patterns" do
    it "handles character classes" do
      dfa = build_simple_dfa(/[a-zA-Z_][a-zA-Z0-9_]*/)

      expect(LexerKit::VM.run_dfa(dfa, "foo_bar123")).to eq(10)
      expect(LexerKit::VM.run_dfa(dfa, "_var")).to eq(4)
      expect(LexerKit::VM.run_dfa(dfa, "123")).to be_nil
    end

    it "handles alternation" do
      dfa = build_simple_dfa(/foo|bar|baz/)

      expect(LexerKit::VM.run_dfa(dfa, "foo")).to eq(3)
      expect(LexerKit::VM.run_dfa(dfa, "bar")).to eq(3)
      expect(LexerKit::VM.run_dfa(dfa, "baz")).to eq(3)
      expect(LexerKit::VM.run_dfa(dfa, "qux")).to be_nil
    end

    it "handles optional components" do
      dfa = build_simple_dfa(/ab?c/)

      expect(LexerKit::VM.run_dfa(dfa, "ac")).to eq(2)
      expect(LexerKit::VM.run_dfa(dfa, "abc")).to eq(3)
    end

    it "handles quantifiers" do
      dfa = build_simple_dfa(/[0-9]{3}/) # Exactly 3 digits

      expect(LexerKit::VM.run_dfa(dfa, "12")).to be_nil
      expect(LexerKit::VM.run_dfa(dfa, "123")).to eq(3)
      expect(LexerKit::VM.run_dfa(dfa, "1234")).to eq(3) # Matches first 3
    end
  end

  describe "edge cases" do
    it "handles minimized DFA (trivial pattern)" do
      # After minimization, simple patterns have few states
      dfa = build_simple_dfa(/a/)

      expect(dfa.state_count).to be >= 2 # At least DEAD + other states
      expect(LexerKit::VM.run_dfa(dfa, "a")).to eq(1)
    end

    it "handles DFA with no accepting states" do
      # Manually construct a valid non-accepting DFA
      # state_count: 2, class_count: 1 → transitions must have 2 elements
      dfa = LexerKit::IR::DFATable.new(
        state_count: 2,
        byte_class: Array.new(256, 0), # All bytes map to class 0
        transitions: [0, 1], # state 0 → 0, state 1 → 1 (loops forever)
        accept_states: {} # No accepting states
      )

      expect(LexerKit::VM.run_dfa(dfa, "aaa")).to be_nil
    end

    it "handles large state counts" do
      # Complex patterns create many states
      dfa = build_simple_dfa(/[a-z]{20}/) # Exactly 20 lowercase letters

      expect(dfa.state_count).to be > 10
      expect(LexerKit::VM.run_dfa(dfa, "a" * 20)).to eq(20)
      expect(LexerKit::VM.run_dfa(dfa, "a" * 19)).to be_nil
    end
  end

  describe "byte class compression" do
    it "reduces table size by grouping equivalent bytes" do
      dfa = build_simple_dfa(/[0-9]+/)

      # Without compression: 256 classes
      # With compression: should be much fewer
      expect(dfa.class_count).to be < 256

      # Transition table size: state_count × class_count
      expected_size = dfa.state_count * dfa.class_count
      expect(dfa.transitions.size).to eq(expected_size)
    end

    it "groups all digits into same byte class" do
      dfa = build_simple_dfa(/[0-9]+/)

      digit_classes = ("0".."9").map { |d| dfa.byte_class[d.ord] }
      expect(digit_classes.uniq.size).to eq(1)
    end

    it "achieves compression compared to uncompressed size" do
      dfa = build_simple_dfa(/[a-z]+/)

      # Calculate compression ratio
      uncompressed_size = dfa.state_count * 256
      compressed_size = dfa.state_count * dfa.class_count
      compression_ratio = compressed_size.to_f / uncompressed_size

      # Should achieve some compression
      expect(compression_ratio).to be < 1.0
      expect(dfa.class_count).to be < 256
    end

    it "preserves correctness with compression" do
      # Verify compression doesn't break matching
      dfa = build_simple_dfa(/[a-zA-Z0-9_]+/)

      test_strings = %w[abc ABC a1b2 _foo 123]
      test_strings.each do |str|
        expect(LexerKit::VM.run_dfa(dfa, str)).to eq(str.length)
      end
    end
  end
end
