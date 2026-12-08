# frozen_string_literal: true

module LexerKit
  class Builder
    # A keyword of a mode: the string value (bytes) names a match of the mode's Regexp tokens.
    KeywordDef = Data.define(:name, :value, :location)

    # TokenDef represents a token definition from the DSL.
    class TokenDef
      attr_reader :name, :pattern, :skip, :push, :pop, :location, :meta, :delimited, :delimiter, :escape, :scan_open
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
        meta: nil,
        scan_open: nil,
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
        @meta = meta
        @scan_open = scan_open # the open delimiter of a scan_until; its close is the delimiter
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

      # Check if this is a scan_until token, from its open delimiter through its close
      def scan?
        !@scan_open.nil?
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
        parts << "meta=#{@meta.inspect}" if @meta
        parts << ">"
        parts.join(" ")
      end
    end
  end
end
