# frozen_string_literal: true

module LexerKit
  class LexStream
    # Ruby implementation of higher-level LexStream methods.
    #
    # Performance-critical methods (eof?, advance, token_id, start, len,
    # peek_token_id, peek_start, peek_len) are implemented in Rust.
    #
    # Higher-level methods (token_name, text, error?, make_token,
    # peek_token_name, peek_text) are implemented here in Ruby for simplicity.
    #
    # For line/column information, use make_token which returns a Token
    # with optimized line/col lookup via Core::Source.
    #
    # Instance variables (@input, @token_names, @error_token_id, @program)
    # are set directly by Rust during stream creation.
    module RubyMethods
      # @return [String] the original input string
      attr_reader :input

      # Get the token name for the given token ID, or the current token if no ID given.
      #
      # @param id [Integer, nil] token ID (defaults to current token_id)
      # @return [Symbol, nil] token name symbol, or nil if at EOF or invalid ID
      def token_name(id = nil)
        id = token_id if id.nil?
        return nil if id.nil? || id < 0

        @token_names[id]
      end

      # Get the text of the current token.
      #
      # @return [String, nil] token text, or nil if at EOF
      def text
        return nil if eof?

        s = start
        l = len
        return nil if s.nil? || l.nil?

        # Use byteslice to handle byte offsets correctly for multi-byte characters
        @input.byteslice(s, l)
      end

      alias value text

      # Check if the given token ID (or current token) is an error token.
      #
      # @param id [Integer, nil] token ID to check (defaults to current token_id)
      # @return [Boolean] true if error token
      def error?(id = nil)
        id = token_id if id.nil?
        return false if id.nil? || id < 0

        id == LexerKit::INVALID_TOKEN_ID
      end

      # Create a Token object for the current position.
      #
      # @param filename [String, nil] optional filename for diagnostics
      # @return [Core::Token, nil] token object, or nil if at EOF
      def make_token(filename: nil)
        return nil if eof?

        tok_id = token_id
        s = start
        l = len
        return nil if tok_id.nil? || s.nil? || l.nil?

        @program.make_token(tok_id, s, l, input: @input, filename: filename)
      end

      # Peek the token name at offset n from current position.
      #
      # @param n [Integer] offset (default: 1)
      # @return [Symbol, nil] token name, or nil if beyond EOF
      # @raise [ArgumentError] if n is negative
      def peek_token_name(n = 1)
        raise ArgumentError, "offset must be non-negative" if n < 0

        id = peek_token_id(n)
        return nil if id.nil? || id < 0

        @token_names[id]
      end

      # Peek the text at offset n from current position.
      #
      # @param n [Integer] offset (default: 1)
      # @return [String, nil] token text, or nil if beyond EOF
      # @raise [ArgumentError] if n is negative
      def peek_text(n = 1)
        raise ArgumentError, "offset must be non-negative" if n < 0

        s = peek_start(n)
        l = peek_len(n)
        return nil if s.nil? || l.nil?

        # Use byteslice to handle byte offsets correctly for multi-byte characters
        @input.byteslice(s, l)
      end
    end

    # Include Ruby methods into LexStream class (which is defined by Rust)
    include RubyMethods
  end
end
