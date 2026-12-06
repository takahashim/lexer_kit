# frozen_string_literal: true

module LexerKit
  module DFA
    # RegexAST contains immutable AST node types for parsed regular expressions.
    # Uses Ruby's Data class for immutability and value semantics.
    module RegexAST
      # Metadata for AST nodes (source location, original text, etc.)
      Meta = Data.define(:span, :literal_text, :codepoint, :bytes) do
        def to_s
          parts = []
          parts << "span=#{span.inspect}" if span
          parts << "text=#{literal_text.inspect}" if literal_text
          parts << "cp=U+#{codepoint.to_s(16).upcase}" if codepoint
          "{#{parts.join(', ')}}"
        end
      end

      # Literal byte match
      Literal = Data.define(:byte, :meta)

      # Character class (e.g., [a-z], [^0-9])
      # ranges: [[from, to], ...]
      CharClass = Data.define(:ranges, :negated, :meta)

      # Concatenation of patterns
      Concat = Data.define(:children, :meta)

      # Alternation (e.g., a|b|c)
      Alternation = Data.define(:children, :meta)

      # Quantifier (*, +, ?, {n,m})
      # max = nil means unlimited
      Quantifier = Data.define(:child, :min, :max, :greedy, :meta)

      # Grouping (capturing or non-capturing)
      Group = Data.define(:child, :meta)

      # Any character (. pattern) - matches any byte except newline
      Any = Data.define(:meta)

      # Complete regex pattern with flags
      # Wraps an AST node with pattern-level settings
      Regex = Data.define(:ast, :case_insensitive) do
        # Parse a pattern into Regex
        # @param pattern [Regexp, String, Regex, RegexAstProvider]
        # @return [Regex]
        def self.parse(pattern)
          case pattern
          when self
            pattern
          when LexerKit::RegexAstProvider
            pattern.to_regex
          else
            if pattern.is_a?(Regexp) && pattern.options.anybits?(Regexp::EXTENDED | Regexp::MULTILINE)
              raise LexerKit::ParseError, "regex flags other than /i are not supported: #{pattern.inspect}"
            end

            source = pattern.is_a?(Regexp) ? pattern.source : pattern
            case_insensitive = pattern.is_a?(Regexp) && pattern.casefold?
            ast = RegexParser.new(source).parse
            new(ast: ast, case_insensitive: case_insensitive)
          end
        end
      end
    end
  end
end
