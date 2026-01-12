# frozen_string_literal: true

module LexerKit
  class Builder
    # TokenDef represents a token definition from the DSL.
    class TokenDef
      attr_reader :name, :pattern, :skip, :push, :pop, :location, :meta
      attr_reader :delimited, :delimiter, :escape, :text_block
      attr_accessor :inner_mode, :token_id

      def initialize(
        name:,
        pattern:,
        skip: false,
        push: nil,
        pop: false,
        delimited: false,
        delimiter: nil,
        escape: nil,
        text_block: nil,
        meta: nil,
        location: nil
      )
        @name = name
        @pattern = pattern
        @skip = skip
        @push = push
        @pop = pop
        @delimited = delimited
        @delimiter = delimiter
        @escape = escape
        @text_block = text_block
        @meta = meta
        @inner_mode = nil
        @token_id = nil
        @location = location
      end

      # Check if pattern is a literal string
      def literal?
        @pattern.is_a?(String)
      end

      # Check if pattern is a regex
      def regex?
        @pattern.is_a?(Regexp) || @pattern.is_a?(LexerKit::RegexAstProvider)
      end

      # Check if this is a delimited token (like TEXT in templates)
      def delimited?
        @delimited
      end

      def inspect
        parts = ["#<TokenDef :#{@name}"]
        parts << @pattern.inspect if @pattern
        parts << "skip" if @skip
        parts << "push=#{@push}" if @push
        parts << "pop" if @pop
        parts << "delimited=#{@delimiter.inspect}" if @delimited
        parts << "escape=#{@escape.inspect}" if @escape
        parts << "text_block" if @text_block
        parts << "meta=#{@meta.inspect}" if @meta
        parts << ">"
        parts.join(" ")
      end
    end
  end
end
