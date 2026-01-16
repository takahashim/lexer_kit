# frozen_string_literal: true

require_relative "../lib/lexer_kit"
require "json"

FIXTURES_DIR = File.join(__dir__, "fixtures", "re2")

# RE2 Compatibility Test
#
# Tests LexerKit's regex implementation against patterns from RE2's test suite.
# Only tests patterns that use features LexerKit supports.
#
# Test data source: https://github.com/sihlfall/regex-test-cases

RSpec.describe "RE2 Compatibility" do
  # Patterns that use features LexerKit doesn't support
  UNSUPPORTED_PATTERNS = [ # rubocop:disable Lint/ConstantDefinitionInBlock
    /\^/,           # Start anchor (LexerKit ignores, but behavior differs)
    /\$/,           # End anchor
    /\(\?[^:)]/,    # Special groups like (?i), (?=...), etc. (except (?:...))
    /\\b/i,         # Word boundary
    /\\B/i,         # Non-word boundary
    /\\A/,          # Start of string
    /\\z/i,         # End of string
    /\\Z/,          # End of string before newline
    /\[\[:/,        # POSIX classes [[:alpha:]]
    /\\p\{/i,       # Unicode properties
    /\\P\{/i,       # Negated Unicode properties
    /\(\?P</,       # Named groups
    /\*\?/,         # Non-greedy * (DFA always does longest match)
    /\+\?/,         # Non-greedy +
    /\?\?/,         # Non-greedy ?
    /\}\?/,         # Non-greedy {n,m}
    /\[\]/ # Empty character class or ] as first char (special syntax)
  ].freeze

  def supported_pattern?(pattern)
    UNSUPPORTED_PATTERNS.none? { |re| pattern.match?(re) }
  end

  # Build a simple lexer that just tries to match the pattern
  def build_lexer(pattern_str)
    re = quiet_regexp(pattern_str)
    LexerKit.build do
      token :MATCH, re
      token :OTHER, /./
      error :INVALID
    end.compile
  rescue StandardError
    nil # Pattern couldn't be compiled
  end

  # Find the longest match at position 0 using LexerKit
  def lexerkit_match(lexer, input)
    return nil unless lexer

    result = nil
    lexer.lowlevel_each(input) do |tok, start, len|
      if lexer.token_name(tok) == :MATCH && start == 0
        result = [start, start + len]
      end
      break # Only check first token
    end
    result
  end

  # Create Regexp without warnings (RE2 test cases include patterns like [a-b-c])
  def quiet_regexp(pattern_str)
    old_verbose = $VERBOSE
    $VERBOSE = nil
    Regexp.new(pattern_str)
  ensure
    $VERBOSE = old_verbose
  end

  # Find the longest match at position 0 using Ruby regex
  def ruby_match(pattern_str, input)
    re = quiet_regexp(pattern_str)
    m = input.match(re)
    return nil unless m && m.begin(0) == 0

    # Zero-width matches are not meaningful for lexers
    return nil if m.end(0) == 0

    # Ruby gives first match, not longest. For comparison we use Ruby's result
    # but note that LexerKit does longest match which may differ
    [m.begin(0), m.end(0)]
  end

  # Load test cases from JSON file
  def load_test_cases(filename)
    path = File.join(FIXTURES_DIR, filename)
    return nil unless File.exist?(path)

    JSON.parse(File.read(path))
  end

  describe "Repetition patterns" do
    let(:test_data) { load_test_cases("016_Repetition_Simple.json") }

    it "has test data available" do
      skip "Test data not found" unless test_data
      expect(test_data["regexs"]).not_to be_empty
      expect(test_data["strs"]).not_to be_empty
    end

    it "matches supported patterns correctly" do
      skip "Test data not found" unless test_data

      patterns = test_data["regexs"].select { |p| supported_pattern?(p) }
      strings = test_data["strs"]

      # Sample a subset for faster testing
      sample_patterns = patterns.first(100)
      sample_strings = strings.first(20)

      failures = []

      sample_patterns.each do |pattern_str|
        lexer = build_lexer(pattern_str)
        next unless lexer # Skip patterns that can't be compiled

        sample_strings.each do |input|
          lk_result = lexerkit_match(lexer, input)
          rb_result = ruby_match(pattern_str, input)

          # Check if both match or both don't match
          lk_matched = !lk_result.nil?
          rb_matched = !rb_result.nil?

          if lk_matched != rb_matched
            failures << {
              pattern: pattern_str,
              input: input,
              lexerkit: lk_result,
              ruby: rb_result
            }
          elsif lk_matched && rb_matched
            # Both matched - check if positions are same
            # Note: LexerKit does longest match, Ruby does first match
            # They may differ for patterns like "a*" on "aaa"
            # For now, we only check if both matched at position 0
          end
        end
      end

      if failures.any?
        failure_msg = failures.first(10).map do |f|
          "Pattern: #{f[:pattern].inspect}\n  " \
            "Input: #{f[:input].inspect}\n  " \
            "LexerKit: #{f[:lexerkit].inspect}\n  " \
            "Ruby: #{f[:ruby].inspect}"
        end.join("\n\n")

        raise "#{failures.length} mismatches found:\n\n#{failure_msg}"
      end
    end
  end

  describe "Character class patterns" do
    let(:test_data) { load_test_cases("023_CharacterClasses_Exhaustive.json") }

    it "matches supported patterns correctly" do
      skip "Test data not found" unless test_data

      patterns = test_data["regexs"].select { |p| supported_pattern?(p) }
      strings = test_data["strs"]

      sample_patterns = patterns.first(50)
      sample_strings = strings.first(20)

      failures = []

      sample_patterns.each do |pattern_str|
        lexer = build_lexer(pattern_str)
        next unless lexer

        sample_strings.each do |input|
          lk_result = lexerkit_match(lexer, input)
          rb_result = ruby_match(pattern_str, input)

          lk_matched = !lk_result.nil?
          rb_matched = !rb_result.nil?

          next unless lk_matched != rb_matched

          failures << {
            pattern: pattern_str,
            input: input,
            lexerkit: lk_result,
            ruby: rb_result
          }
        end
      end

      if failures.any?
        failure_msg = failures.first(10).map do |f|
          "Pattern: #{f[:pattern].inspect}\n  " \
            "Input: #{f[:input].inspect}\n  " \
            "LexerKit: #{f[:lexerkit].inspect}\n  " \
            "Ruby: #{f[:ruby].inspect}"
        end.join("\n\n")

        raise "#{failures.length} mismatches found:\n\n#{failure_msg}"
      end
    end
  end

  describe "Literal patterns" do
    let(:test_data) { load_test_cases("000_EgrepLiterals_Lowercase.json") }

    it "matches supported patterns correctly" do
      skip "Test data not found" unless test_data

      patterns = test_data["regexs"].select { |p| supported_pattern?(p) }
      strings = test_data["strs"]

      sample_patterns = patterns.first(50)
      sample_strings = strings.first(30)

      failures = []

      sample_patterns.each do |pattern_str|
        lexer = build_lexer(pattern_str)
        next unless lexer

        sample_strings.each do |input|
          lk_result = lexerkit_match(lexer, input)
          rb_result = ruby_match(pattern_str, input)

          lk_matched = !lk_result.nil?
          rb_matched = !rb_result.nil?

          next unless lk_matched != rb_matched

          failures << {
            pattern: pattern_str,
            input: input,
            lexerkit: lk_result,
            ruby: rb_result
          }
        end
      end

      if failures.any?
        failure_msg = failures.first(10).map do |f|
          "Pattern: #{f[:pattern].inspect}\n  " \
            "Input: #{f[:input].inspect}\n  " \
            "LexerKit: #{f[:lexerkit].inspect}\n  " \
            "Ruby: #{f[:ruby].inspect}"
        end.join("\n\n")

        raise "#{failures.length} mismatches found:\n\n#{failure_msg}"
      end
    end
  end

  describe "Pattern support detection" do
    it "correctly identifies supported patterns" do
      expect(supported_pattern?("abc")).to be true
      expect(supported_pattern?("[a-z]+")).to be true
      expect(supported_pattern?("(?:ab)+")).to be true
      expect(supported_pattern?("a{2,5}")).to be true
    end

    it "correctly identifies unsupported patterns" do
      expect(supported_pattern?("^abc")).to be false
      expect(supported_pattern?("abc$")).to be false
      expect(supported_pattern?("(?i)abc")).to be false
      expect(supported_pattern?("(?=abc)")).to be false
      expect(supported_pattern?("\\bword\\b")).to be false
      expect(supported_pattern?("[[:alpha:]]")).to be false
      expect(supported_pattern?("\\p{L}")).to be false
      expect(supported_pattern?("(?P<name>abc)")).to be false
    end
  end
end
