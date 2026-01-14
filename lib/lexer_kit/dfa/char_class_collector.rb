# frozen_string_literal: true

module LexerKit
  module DFA
    # CharClassCollector collects character class items and builds appropriate AST.
    # Separates character class semantics (byte/codepoint handling, case folding)
    # from parsing control flow.
    class CharClassCollector
      include RegexAST
      include CaseFolding

      def initialize(case_insensitive:)
        @case_insensitive = case_insensitive
        @byte_ranges = []
        @codepoint_ranges = []
      end

      # Add a single item (byte or codepoint)
      def add_item(item)
        if item[:type] == :byte
          case_fold_byte(item[:value]).each { |b| @byte_ranges << [b, b] }
        else
          @codepoint_ranges << [item[:value], item[:value]]
        end
      end

      # Add a range of items
      def add_range(start_item, end_item)
        raise ArgumentError, "mixed byte and multibyte range in char class" if start_item[:type] != end_item[:type]

        if start_item[:type] == :byte
          case_fold_range(start_item[:value], end_item[:value]).each do |r|
            @byte_ranges << r
          end
        else
          start_cp = start_item[:value]
          end_cp = end_item[:value]
          raise ArgumentError, "invalid multibyte range" if start_cp > end_cp

          @codepoint_ranges << [start_cp, end_cp]
        end
      end

      # Build the final AST
      def to_ast(negated:, meta:)
        validate_negated_multibyte!(negated)
        ascii_ast = build_ascii_ast(negated, meta)
        utf8_ast = build_utf8_ast(meta)
        combine_asts(ascii_ast, utf8_ast, negated, meta)
      end

      private

      def validate_negated_multibyte!(negated)
        return unless negated && @codepoint_ranges.any?

        raise ArgumentError, "negated char class with multibyte is not supported"
      end

      def build_ascii_ast(negated, meta)
        return nil unless @byte_ranges.any? || negated

        CharClass.new(ranges: @byte_ranges, negated: negated, meta: meta)
      end

      def build_utf8_ast(meta)
        return nil unless @codepoint_ranges.any?

        utf8_ast = Utf8Range.ast_for_ranges(@codepoint_ranges)
        utf8_ast = utf8_ast.with(meta: meta) if utf8_ast.respond_to?(:with)
        utf8_ast
      end

      def combine_asts(ascii_ast, utf8_ast, negated, meta)
        if utf8_ast
          return utf8_ast unless ascii_ast

          return Alternation.new(children: [ascii_ast, utf8_ast], meta: meta)
        end

        ascii_ast || CharClass.new(ranges: [], negated: negated, meta: meta)
      end
    end
  end
end
