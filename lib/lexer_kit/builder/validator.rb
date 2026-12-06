# frozen_string_literal: true

module LexerKit
  class Builder
    # Validator checks builder definitions for errors before compilation.
    class Validator
      def initialize(builder)
        @builder = builder
      end

      # Validate all definitions
      # @raise [LexerKit::BuildError] if validation fails
      def validate!
        validate_mode_references!
        validate_reserved_token_names!
        validate_patterns!
        validate_modes!
        validate_version!
      end

      private

      def validate_patterns!
        @builder.token_defs.each do |token_def|
          next if token_def.delimited?

          pattern = token_def.pattern
          if pattern.is_a?(String)
            next unless pattern.empty?

            error!(token_def.location, "token :#{token_def.name} has an empty pattern")
          end
          next if token_def.regex?

          error!(token_def.location, "token :#{token_def.name} needs a String or Regexp pattern, got #{pattern.inspect}")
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

          message = ":INVALID is reserved for error tokens"
          raise LexerKit::BuildError.from_location(token_def.location, message)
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
