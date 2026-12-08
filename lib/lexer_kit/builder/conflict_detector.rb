# frozen_string_literal: true

module LexerKit
  class Builder
    # ConflictDetector analyzes token patterns to detect potential conflicts.
    # A conflict occurs when multiple patterns can match the same input.
    class ConflictDetector
      Conflict = Struct.new(:type, :token1, :token2, :description, keyword_init: true)

      def initialize(builder)
        @builder = builder
        @conflicts = []
      end

      # Detect all conflicts in the lexer definition
      # @return [Array<Conflict>]
      def detect
        @conflicts = []

        @builder.mode_defs.each do |_mode_name, mode_def|
          detect_mode_conflicts(mode_def)
        end

        @conflicts
      end

      private

      def detect_mode_conflicts(mode_def)
        tokens = mode_def.tokens

        # Check each pair of tokens
        tokens.each_with_index do |token1, i|
          tokens[(i + 1)..].each do |token2|
            check_pair(token1, token2)
          end
        end
      end

      def check_pair(token1, token2)
        # Skip if both have the same name (same token defined multiple times is ok)
        return if token1.name == token2.name
        # A delimited token has no pattern: it scans its whole mode. A scan_until token has none
        # either: it scans from its open to its close.
        return if token1.delimited? || token2.delimited? || token1.scan? || token2.scan?

        pattern1 = token1.pattern
        pattern2 = token2.pattern

        if pattern1.is_a?(String) && pattern2.is_a?(String)
          check_literal_pair(token1, token2)
        elsif pattern1.is_a?(String) && pattern2.is_a?(Regexp)
          check_literal_regex_pair(token1, token2)
        elsif pattern1.is_a?(Regexp) && pattern2.is_a?(String)
          check_literal_regex_pair(token2, token1)
        else
          # A literal against another kind of pattern (e.g. utf8_range): compare as regexes
          check_regex_pair(token1, token2, as_regex(pattern1), as_regex(pattern2))
        end
      end

      def as_regex(pattern)
        pattern.is_a?(String) ? Regexp.new(Regexp.escape(pattern)) : pattern
      end

      def check_literal_pair(token1, token2)
        lit1 = token1.pattern
        lit2 = token2.pattern

        if lit1 == lit2
          @conflicts << Conflict.new(
            type: :identical,
            token1: token1.name,
            token2: token2.name,
            description: "identical patterns '#{lit1}' (#{token1.name} wins)"
          )
        elsif lit1.start_with?(lit2)
          # lit2 is a prefix of lit1 - this is usually OK due to longest-match
          # But we should warn if they have the same first byte
          @conflicts << Conflict.new(
            type: :prefix,
            token1: token2.name,
            token2: token1.name,
            description: "'#{lit2}' is a prefix of '#{lit1}' (longest match: #{token1.name} preferred for '#{lit1}')"
          )
        elsif lit2.start_with?(lit1)
          @conflicts << Conflict.new(
            type: :prefix,
            token1: token1.name,
            token2: token2.name,
            description: "'#{lit1}' is a prefix of '#{lit2}' (longest match: #{token2.name} preferred for '#{lit2}')"
          )
        end
      end

      def check_literal_regex_pair(literal_token, regex_token)
        literal = literal_token.pattern
        regex = regex_token.pattern

        # Check if the regex matches the whole literal
        return unless Regexp.new("\\A(?:#{regex.source})\\z", regex.options).match?(literal)

        @conflicts << Conflict.new(
          type: :literal_matches_regex,
          token1: literal_token.name,
          token2: regex_token.name,
          description: "'#{literal}' matches regex /#{regex.source}/ " \
                       "(definition order determines winner: #{literal_token.name} if defined first)"
        )
      end

      def check_regex_pair(token1, token2, pattern1 = token1.pattern, pattern2 = token2.pattern)
        # For regex pairs, we need to check if they can match the same string
        # We do this by building a combined DFA and checking for states
        # that accept both patterns

        # Check first byte overlap
        regex1 = DFA::RegexAST::Regex.parse(pattern1)
        regex2 = DFA::RegexAST::Regex.parse(pattern2)
        first_bytes1 = DFA.first_byte_set(regex1)
        first_bytes2 = DFA.first_byte_set(regex2)
        common_bytes = first_bytes1 & first_bytes2

        return if common_bytes.empty?

        # Build combined DFA and check for multi-accept states
        begin
          overlapping_examples = find_overlapping_strings(pattern1, pattern2)

          if overlapping_examples.any?
            examples_str = overlapping_examples.first(3).map(&:inspect).join(", ")
            @conflicts << Conflict.new(
              type: :regex_overlap,
              token1: token1.name,
              token2: token2.name,
              description: "both patterns can match: #{examples_str} " \
                           "(definition order determines winner)"
            )
          end
        rescue StandardError
          # If DFA construction fails, just report potential overlap based on first bytes
          if common_bytes.size <= 10
            bytes_str = common_bytes.to_a.map { |b| b.chr.inspect }.join(", ")
            @conflicts << Conflict.new(
              type: :first_byte_overlap,
              token1: token1.name,
              token2: token2.name,
              description: "patterns share first bytes: #{bytes_str} (potential conflict)"
            )
          else
            @conflicts << Conflict.new(
              type: :first_byte_overlap,
              token1: token1.name,
              token2: token2.name,
              description: "patterns share #{common_bytes.size} first bytes (potential conflict)"
            )
          end
        end
      end

      # Find example strings that both patterns can match
      def find_overlapping_strings(pattern1, pattern2)
        examples = []

        # Build DFA for each pattern
        regex1 = DFA::RegexAST::Regex.parse(pattern1)
        regex2 = DFA::RegexAST::Regex.parse(pattern2)
        dfa1 = DFA.compile_regex(regex1, 1)
        dfa2 = DFA.compile_regex(regex2, 2)

        # BFS over bytes to find accepting strings
        # State: [dfa1_state, dfa2_state, accumulated bytes]
        queue = [[1, 1, "".b]]
        visited = Set.new
        max_depth = 10

        while queue.any? && examples.size < 5
          dfa1_state, dfa2_state, str = queue.shift

          next if str.length > max_depth
          next if visited.include?([dfa1_state, dfa2_state])

          visited << [dfa1_state, dfa2_state]

          # Check if both DFAs accept at this point
          if dfa1.accept(dfa1_state) && dfa2.accept(dfa2_state) && !str.empty?
            text = str.dup.force_encoding(Encoding::UTF_8)
            examples << (text.valid_encoding? ? text : str)
            next
          end

          # Explore transitions
          (0..255).each do |byte|
            next_state1 = dfa1.transition(dfa1_state, byte)
            next_state2 = dfa2.transition(dfa2_state, byte)

            # Both must have valid transitions
            next if next_state1.zero? || next_state2.zero?

            queue << [next_state1, next_state2, str + byte.chr]
          end
        end

        examples
      end
    end
  end
end
