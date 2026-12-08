# frozen_string_literal: true

module LexerKit
  class Builder
    # ModeDef represents a lexer mode definition.
    class ModeDef
      attr_reader :name, :tokens, :keywords, :location
      attr_accessor :delimited

      def initialize(name, location: nil)
        @name = name
        @tokens = []
        @keywords = []
        @delimited = nil
        @location = location
      end

      def add_token(token_def)
        @tokens << token_def
      end

      def add_keyword(keyword_def)
        @keywords << keyword_def
      end

      # Get all literal tokens (for SWITCH_BYTE optimization)
      def literal_tokens
        @tokens.select(&:literal?)
      end

      # Get all regex tokens
      def regex_tokens
        @tokens.select(&:regex?)
      end

      # Get all scan_until tokens
      def scan_tokens
        @tokens.select(&:scan?)
      end

      def inspect
        "#<ModeDef :#{@name} tokens=#{@tokens.size}>"
      end
    end
  end
end
