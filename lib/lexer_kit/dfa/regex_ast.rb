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
          regex =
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
              new(ast: RegexParser.new(source).parse, case_insensitive: case_insensitive)
            end
          validate_ast!(regex.ast)
          regex
        end

        # Validate a supplied AST (from a RegexAstProvider, or built directly):
        # the NFA builder assumes bytes are nil or 0..255, ranges are ordered
        # within 0..255, and quantifier bounds are sane. Anything else fails
        # here as a ParseError instead of a silently unmatched branch later.
        def self.validate_ast!(node)
          case node
          when Literal
            byte = node.byte
            unless byte.nil? || (byte.is_a?(Integer) && byte.between?(0, 255))
              raise LexerKit::ParseError,
                    "invalid pattern AST: Literal byte must be nil or 0..255, got #{byte.inspect}"
            end
          when CharClass
            validate_ranges!(node.ranges)
          when Concat, Alternation
            unless node.children.is_a?(Array)
              raise LexerKit::ParseError,
                    "invalid pattern AST: #{node.class} children must be an Array, got #{node.children.inspect}"
            end

            node.children.each { |child| validate_ast!(child) }
          when Quantifier
            validate_quantifier_bounds!(node)
            validate_ast!(node.child)
          when Group
            validate_ast!(node.child)
          when Any
            nil
          else
            raise LexerKit::ParseError, "invalid pattern AST: unknown node #{node.inspect}"
          end
        end

        def self.validate_ranges!(ranges)
          unless ranges.is_a?(Array) && ranges.all? { |range| range.is_a?(Array) && range.size == 2 }
            raise LexerKit::ParseError,
                  "invalid pattern AST: CharClass ranges must be an Array of [from, to] pairs, " \
                  "got #{ranges.inspect}"
          end

          ranges.each do |from, to|
            next if from.is_a?(Integer) && to.is_a?(Integer) && from.between?(0, 255) &&
                    to.between?(0, 255) && from <= to

            raise LexerKit::ParseError,
                  "invalid pattern AST: CharClass range must satisfy 0 <= from <= to <= 255, " \
                  "got #{[from, to].inspect}"
          end
        end

        def self.validate_quantifier_bounds!(node)
          min = node.min
          max = node.max
          return if min.is_a?(Integer) && min >= 0 && (max.nil? || (max.is_a?(Integer) && max >= min))

          raise LexerKit::ParseError,
                "invalid pattern AST: Quantifier bounds must satisfy 0 <= min <= max " \
                "(max may be nil), got min=#{min.inspect} max=#{max.inspect}"
        end
      end
    end
  end
end
