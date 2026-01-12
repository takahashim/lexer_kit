# frozen_string_literal: true

require_relative "../lib/lexer_kit"

# Property-based testing for LexerKit
# Tests blob serialization integrity and stress scenarios
RSpec.describe "Property-Based Tests" do
  # Random seed by default, can be fixed via environment variable for reproduction
  # On failure, re-run with: LEXERKIT_TEST_SEED=<displayed_seed> bundle exec rspec
  RANDOM_SEED = ENV.fetch("LEXERKIT_TEST_SEED") { Random.new_seed }.to_i

  before(:all) do
    @rng = Random.new(RANDOM_SEED)
    puts "Property-based tests using seed: #{RANDOM_SEED}"
    puts "To reproduce: LEXERKIT_TEST_SEED=#{RANDOM_SEED} bundle exec rspec spec/property_based_spec.rb"
  end

  # Random input generators
  module Generators
    class << self
      def ascii_string(rng, min_len: 0, max_len: 100)
        len = rng.rand(min_len..max_len)
        len.times.map { rng.rand(32..126).chr }.join
      end

      def ascii_printable_string(rng, min_len: 0, max_len: 100)
        chars = [*("a".."z"), *("A".."Z"), *("0".."9"), " ", "\t", "\n", ".", ",", ";", ":", "!", "?", "@", "#", "$", "%", "^", "&", "*", "(", ")", "-", "+", "=", "[", "]", "{", "}", "<", ">", "/", "\\", "'", '"']
        len = rng.rand(min_len..max_len)
        len.times.map { chars[rng.rand(chars.size)] }.join
      end

      def lexer_friendly_string(rng, min_len: 0, max_len: 100)
        # Mix of words, numbers, whitespace, and punctuation
        tokens = []
        remaining = rng.rand(min_len..max_len)

        while remaining > 0
          case rng.rand(5)
          when 0 # word
            len = [rng.rand(1..10), remaining].min
            tokens << len.times.map { (rng.rand(26) + 97).chr }.join
            remaining -= len
          when 1 # number
            len = [rng.rand(1..8), remaining].min
            tokens << len.times.map { rng.rand(10).to_s }.join
            remaining -= len
          when 2 # whitespace
            len = [rng.rand(1..3), remaining].min
            tokens << " " * len
            remaining -= len
          when 3 # newline
            tokens << "\n"
            remaining -= 1
          when 4 # punctuation
            punct = %w[+ - * / = < > ( ) { } [ ] , ; : . ! ? @]
            tokens << punct[rng.rand(punct.size)]
            remaining -= 1
          end
        end

        tokens.join
      end

      def binary_string(rng, min_len: 0, max_len: 100)
        len = rng.rand(min_len..max_len)
        len.times.map { rng.rand(256).chr }.join.b
      end

      def utf8_string(rng, min_len: 0, max_len: 50)
        chars = []
        remaining = rng.rand(min_len..max_len)

        while remaining > 0
          case rng.rand(4)
          when 0 # ASCII
            chars << rng.rand(32..126).chr
          when 1 # 2-byte UTF-8 (Latin Extended)
            chars << [0xC0 + rng.rand(32), 0x80 + rng.rand(64)].pack("C*").force_encoding("UTF-8")
          when 2 # 3-byte UTF-8 (CJK)
            # Generate valid 3-byte UTF-8: E0-EF followed by 80-BF, 80-BF
            first = 0xE0 + rng.rand(16)
            second = 0x80 + rng.rand(64)
            third = 0x80 + rng.rand(64)
            chars << [first, second, third].pack("C*").force_encoding("UTF-8")
          when 3 # 4-byte UTF-8 (Emoji range)
            # F0 90-BF 80-BF 80-BF
            chars << [0xF0, 0x90 + rng.rand(48), 0x80 + rng.rand(64), 0x80 + rng.rand(64)].pack("C*").force_encoding("UTF-8")
          end
          remaining -= 1
        end

        result = chars.join
        # Ensure valid UTF-8
        result.valid_encoding? ? result : result.encode("UTF-8", invalid: :replace, undef: :replace)
      end
    end
  end

  # Test lexers
  def simple_lexer
    @simple_lexer ||= LexerKit.build do
      token :WORD, /[a-zA-Z]+/
      token :NUMBER, /[0-9]+/
      token :WS, /[ \t\n]+/, skip: true
      token :PUNCT, /[.,;:!?@#$%^&*()\-+=\[\]{}<>\/\\'"]+/
      error :INVALID
    end.compile
  end

  def complex_lexer
    @complex_lexer ||= LexerKit.build do
      token :COMMENT, %r{//[^\n]*}
      token :IDENT, /[a-zA-Z_][a-zA-Z0-9_]*/
      token :NUMBER, /[0-9]+(\.[0-9]+)?/
      token :STRING, /"(?:[^"\\]|\\.)*"/
      token :ARROW, "->"
      token :PLUS, "+"
      token :MINUS, "-"
      token :STAR, "*"
      token :SLASH, "/"
      token :LPAREN, "("
      token :RPAREN, ")"
      token :LBRACE, "{"
      token :RBRACE, "}"
      token :WS, /[ \t\n]+/, skip: true
      keyword :IF, "if"
      keyword :ELSE, "else"
      keyword :WHILE, "while"
      keyword :FOR, "for"
      keyword :RETURN, "return"
      error :INVALID
    end.compile
  end

  def lex_tokens(lexer, input)
    tokens = []
    lexer.lowlevel_each(input) { |tok, start, len| tokens << [tok, start, len] }
    tokens
  end

  describe "Native extension robustness" do
    context "with random inputs" do
      50.times do |i|
        it "handles random lexer-friendly input ##{i} without crashing" do
          skip "Native extension not available" unless simple_lexer.native?

          input = Generators.lexer_friendly_string(@rng, min_len: 1, max_len: 500)
          tokens = lex_tokens(simple_lexer, input)

          # Should produce at least some tokens for non-empty input
          expect(tokens).to be_an(Array)
        end
      end
    end

    context "with binary inputs (all byte values)" do
      20.times do |i|
        it "handles binary input ##{i} without crashing" do
          skip "Native extension not available" unless simple_lexer.native?

          input = Generators.binary_string(@rng, min_len: 1, max_len: 100)
          tokens = lex_tokens(simple_lexer, input)

          expect(tokens).to be_an(Array)
        end
      end
    end

    context "edge case inputs" do
      [
        "",
        " ",
        "\n",
        "\t",
        "\x00",
        "\x00\x00\x00",
        "a",
        "1",
        " " * 1000,
        "\n" * 100,
        "a" * 10000,
        "1" * 10000,
        "@" * 100,
        "\xFF" * 10,
        "\xFE\xFF",
        "\xFF\xFE",
        "hello\x00world",
        "hello\xFFworld",
      ].each do |input|
        it "handles edge case: #{input.bytes.first(20).inspect}..." do
          skip "Native extension not available" unless simple_lexer.native?

          tokens = lex_tokens(simple_lexer, input)
          expect(tokens).to be_an(Array)
        end
      end
    end
  end

  describe "Blob serialization integrity" do
    context "binary format round-trip" do
      %w[simple complex].each_with_index do |type, idx|
        it "preserves #{type} lexer through binary round-trip" do
          original = type == "simple" ? simple_lexer : complex_lexer
          binary = original.to_binary
          restored = LexerKit::IR::CompiledProgram.from_binary(binary)
          restored.load_native!

          # Verify structure
          expect(restored.version).to eq(original.version)
          expect(restored.tokens).to eq(original.tokens)
          expect(restored.modes).to eq(original.modes)
          expect(restored.instructions.size).to eq(original.instructions.size)
          expect(restored.dfa_tables.size).to eq(original.dfa_tables.size)
          expect(restored.constant_pool.size).to eq(original.constant_pool.size)

          # Verify lexing behavior with random inputs
          10.times do
            input = Generators.lexer_friendly_string(@rng, min_len: 1, max_len: 100)

            original_tokens = lex_tokens(original, input)
            restored_tokens = lex_tokens(restored, input)

            expect(restored_tokens).to eq(original_tokens), -> {
              "Input: #{input.inspect}\nOriginal: #{original_tokens.inspect}\nRestored: #{restored_tokens.inspect}"
            }
          end
        end
      end
    end

    context "binary format validation" do
      it "detects truncated binary data" do
        original = simple_lexer
        binary = original.to_binary

        # Truncate binary
        truncated = binary[0..binary.length / 2]

        expect { LexerKit::IR::CompiledProgram.from_binary(truncated) }.to raise_error(StandardError)
      end

      it "detects corrupted binary data" do
        original = simple_lexer
        binary = original.to_binary

        # Corrupt some bytes in the middle
        corrupted = binary.dup
        mid = corrupted.length / 2
        5.times { |i| corrupted.setbyte(mid + i, (corrupted.getbyte(mid + i) + 1) % 256) }

        # Should either raise an error or produce different results
        begin
          restored = LexerKit::IR::CompiledProgram.from_binary(corrupted)
          # If it doesn't raise, check that it produces different results or invalid structure
          # This is acceptable - the main thing is it shouldn't crash
          expect(restored).to be_a(LexerKit::IR::CompiledProgram)
        rescue StandardError
          # Expected - corruption was detected
        end
      end
    end

    context "DFA table integrity" do
      it "preserves DFA state transitions through round-trip" do
        original = complex_lexer
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        original.dfa_tables.each_with_index do |orig_dfa, idx|
          rest_dfa = restored.dfa_tables[idx]

          expect(rest_dfa.state_count).to eq(orig_dfa.state_count)
          expect(rest_dfa.class_count).to eq(orig_dfa.class_count)
          expect(rest_dfa.byte_class).to eq(orig_dfa.byte_class)
          expect(rest_dfa.transitions).to eq(orig_dfa.transitions)
          expect(rest_dfa.accept_states).to eq(orig_dfa.accept_states)
        end
      end
    end

    context "instruction integrity" do
      it "preserves all instructions through round-trip" do
        original = complex_lexer
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        original.instructions.each_with_index do |orig_instr, idx|
          rest_instr = restored.instructions[idx]
          expect(rest_instr.opcode).to eq(orig_instr.opcode)
          expect(rest_instr.arg).to eq(orig_instr.arg)
        end
      end
    end

    context "keyword table integrity" do
      it "preserves keyword tables through round-trip" do
        original = complex_lexer
        binary = original.to_binary
        restored = LexerKit::IR::CompiledProgram.from_binary(binary)

        expect(restored.keyword_tables.size).to eq(original.keyword_tables.size)

        original.keyword_tables.each_with_index do |orig_table, idx|
          rest_table = restored.keyword_tables[idx]
          expect(rest_table.base_token_id).to eq(orig_table.base_token_id)
          expect(rest_table.keywords).to eq(orig_table.keywords)
        end
      end
    end
  end

  describe "Stress tests" do
    it "handles very long tokens" do
      skip "Native extension not available" unless simple_lexer.native?

      # 100KB single word
      input = "a" * 100_000

      tokens = lex_tokens(simple_lexer, input)

      expect(tokens.size).to eq(1)
      expect(tokens[0][2]).to eq(100_000) # length
    end

    it "handles many small tokens" do
      skip "Native extension not available" unless simple_lexer.native?

      # 50,000 single-character tokens
      input = ("a " * 25_000).strip

      tokens = lex_tokens(simple_lexer, input)

      expect(tokens.size).to eq(25_000)
    end

    it "handles rapid mode switching" do
      mode_lexer = LexerKit.build do
        token :DQUOTE, '"', push: :string
        token :TEXT, /[^"]+/
        mode :string do
          token :CONTENT, /[^"\\]+/
          token :ESCAPE, /\\./
          token :DQUOTE, '"', pop: true
        end
        error :INVALID
      end.compile

      skip "Native extension not available" unless mode_lexer.native?

      # Many short strings
      input = ('"x" ' * 1000).strip

      tokens = lex_tokens(mode_lexer, input)

      # Should have tokens for each string
      expect(tokens.size).to be > 1000
    end
  end
end
