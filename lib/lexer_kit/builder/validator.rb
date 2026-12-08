# frozen_string_literal: true

module LexerKit
  class Builder
    # Validator checks builder definitions for errors before compilation.
    class Validator
      # Encodings a Regexp pattern may have (docs/semantics.ja.md 6.3).
      REGEXP_ENCODINGS = [Encoding::UTF_8, Encoding::US_ASCII, Encoding::BINARY].freeze

      def initialize(builder)
        @builder = builder
        @dfas = {}
      end

      # Validate all definitions
      # @raise [LexerKit::BuildError] if validation fails
      def validate!
        validate_mode_references!
        validate_reserved_token_names!
        validate_patterns!
        validate_rules!
        validate_delimiters!
        validate_meta!
        validate_modes!
        validate_keywords!
        validate_version!
      end

      private

      def validate_patterns!
        @builder.token_defs.each do |token_def|
          next if token_def.delimited? || token_def.scan?

          pattern = token_def.pattern
          if pattern.is_a?(String)
            next unless pattern.empty?

            error!(token_def.location, "token :#{token_def.name} has an empty pattern")
          end
          unless token_def.regex?
            error!(token_def.location, "token :#{token_def.name} needs a String or Regexp pattern, got #{pattern.inspect}")
          end
          if pattern.is_a?(Regexp) && !REGEXP_ENCODINGS.include?(pattern.encoding)
            error!(token_def.location, "token :#{token_def.name} has a Regexp in #{pattern.encoding}; " \
                                       "use UTF-8, US-ASCII or BINARY")
          end
          table = dfa(token_def)
          next if table.accepts_nonempty?

          what = table.accept(IR::DFATable::START_STATE) ? "only the empty string" : "nothing"
          error!(token_def.location, "token :#{token_def.name} matches #{what}")
        end
      end

      # The DFA of a token's Regexp pattern, compiled once.
      def dfa(token_def)
        @dfas[token_def] ||= DFA.compile_regex(DFA::RegexAST::Regex.parse(token_def.pattern))
      end

      def validate_rules!
        @builder.token_defs.each do |token_def|
          next unless token_def.push && token_def.pop

          error!(token_def.location, "token :#{token_def.name} has both `push:` and `pop:`")
        end
      end

      # Delimiters are not empty, and an escape is longer than its delimiter and starts or ends with it.
      def validate_delimiters!
        @builder.token_defs.each do |token_def|
          if token_def.scan_open && token_def.scan_open.empty?
            error!(token_def.location, "scan_until :#{token_def.name} has an empty `open:`")
          end
          next unless token_def.delimited? || token_def.scan?

          what = token_def.scan_open ? "scan_until :#{token_def.name}" : "delimited :#{token_def.name}"
          key = token_def.scan_open ? "close" : "delimiter"
          delimiter = token_def.delimiter
          error!(token_def.location, "#{what} needs a String `#{key}:`") unless delimiter.is_a?(String)
          error!(token_def.location, "#{what} has an empty `#{key}:`") if delimiter.empty?
          validate_escape!(token_def, what, key)
        end
      end

      def validate_escape!(token_def, what, key)
        escape = token_def.escape
        return if escape.nil?

        delimiter = token_def.delimiter.b
        error!(token_def.location, "#{what} needs a String `escape:`") unless escape.is_a?(String)
        return if escape.bytesize > delimiter.bytesize && (escape.b.start_with?(delimiter) || escape.b.end_with?(delimiter))

        error!(token_def.location, "#{what} has an `escape:` that is not longer than `#{key}:` " \
                                   "or does not start or end with it")
      end

      # Tokens of the same name have the same meta (none is {}).
      def validate_meta!
        @builder.token_defs.group_by(&:name).each do |name, defs|
          metas = defs.map { |d| d.meta || {} }
          next if metas.uniq.size == 1

          other = defs[metas.index { |m| m != metas.first }]
          error!(other.location, "token :#{name} has a meta different from another token :#{name}")
        end
      end

      # A keyword is a nonempty string, given once in its mode, not named as a rule, and the match of
      # a token of a Regexp pattern in the same mode.
      def validate_keywords!
        rule_names = @builder.token_defs.to_set(&:name)
        @builder.mode_defs.each_value do |mode_def|
          seen = {}
          regexps = mode_def.tokens.select { |t| t.pattern.is_a?(Regexp) }
          mode_def.keywords.each do |keyword|
            label = "keyword :#{keyword.name} #{keyword.value.inspect}"
            error!(keyword.location, "#{label} is empty") if keyword.value.empty?
            error!(keyword.location, "#{label} is already a keyword in mode :#{mode_def.name}") if seen.key?(keyword.value.b)
            error!(keyword.location, "#{label} has the name of a token") if rule_names.include?(keyword.name)
            unless regexps.any? { |t| dfa(t).match?(keyword.value.b) }
              error!(keyword.location, "#{label} matches no token of a Regexp pattern in mode :#{mode_def.name}")
            end
            seen[keyword.value.b] = true
          end
        end
      end

      # A delimited token scans a whole mode, so it is the mode's only token.
      def validate_modes!
        @builder.mode_defs.each_value do |mode_def|
          if mode_def.tokens.empty?
            error!(mode_def.location, "mode :#{mode_def.name} defines no tokens")
          end

          delimited = mode_def.tokens.select(&:delimited?)
          next if delimited.empty? || mode_def.tokens.size == 1

          other = mode_def.tokens.find { |t| !t.equal?(delimited.first) }
          error!(other.location, "mode :#{mode_def.name} has a delimited token, so it can have no other token")
        end
      end

      def validate_version!
        version = @builder.version
        return if version.is_a?(Integer) && version >= 0 && version <= IR::Limits::U32_MAX

        error!(nil, "version must be an Integer from 0 to #{IR::Limits::U32_MAX}, got #{version.inspect}")
      end

      def error!(location, message)
        raise LexerKit::BuildError.from_location(location, message)
      end

      def validate_reserved_token_names!
        @builder.token_defs.each do |token_def|
          next unless token_def.name == :INVALID

          error!(token_def.location, ":INVALID is reserved for error tokens")
        end
      end

      def validate_mode_references!
        defined_modes = @builder.mode_defs.keys.to_set

        @builder.token_defs.each do |token_def|
          next unless token_def.push
          next if defined_modes.include?(token_def.push)

          raise_undefined_mode_error(token_def, defined_modes)
        end
      end

      def raise_undefined_mode_error(token_def, defined_modes)
        mode_name = token_def.push
        suggestion = find_similar_mode(mode_name, defined_modes)

        message = "undefined mode :#{mode_name}"
        notes = suggestion ? ["did you mean :#{suggestion}?"] : nil

        raise LexerKit::BuildError.from_location(token_def.location, message, notes: notes)
      end

      def find_similar_mode(target, candidates)
        target_s = target.to_s
        threshold = [target_s.length / 2, 2].max

        candidates
          .map { |c| [c, levenshtein(target_s, c.to_s)] }
          .select { |_, dist| dist <= threshold }
          .min_by { |_, dist| dist }
          &.first
      end

      def levenshtein(str1, str2)
        return str2.length if str1.empty?
        return str1.length if str2.empty?

        matrix = Array.new(str1.length + 1) { Array.new(str2.length + 1, 0) }
        (0..str1.length).each { |i| matrix[i][0] = i }
        (0..str2.length).each { |j| matrix[0][j] = j }

        (1..str1.length).each do |i|
          (1..str2.length).each do |j|
            cost = str1[i - 1] == str2[j - 1] ? 0 : 1
            matrix[i][j] = [
              matrix[i - 1][j] + 1,
              matrix[i][j - 1] + 1,
              matrix[i - 1][j - 1] + cost
            ].min
          end
        end

        matrix[str1.length][str2.length]
      end
    end
  end
end
