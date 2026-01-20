# frozen_string_literal: true

module LexerKit
  # LexStream provides streaming access to lexed tokens.
  #
  # Performance-critical methods (eof?, advance, token_id, start, len,
  # peek_token_id, peek_start, peek_len) are implemented in Rust.
  #
  # Higher-level methods (token_name, text, error?, line_col, make_token,
  # peek_token_name, peek_text) are implemented here in Ruby for simplicity.
  class LexStream
    # @return [String] the original input string
    attr_reader :input

    # Called from Rust after creating the stream to set up Ruby-side state.
    # @api private
    def initialize_ruby_state(input, token_names, error_token_id, program)
      @input = input
      @token_names = token_names
      @error_token_id = error_token_id
      @program = program
    end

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

      id == @error_token_id
    end

    # Get the line and column for the current token position.
    #
    # @return [Array(Integer, Integer), nil] [line, col] (1-based), or nil if at EOF
    def line_col
      return nil if eof?

      pos = start
      return nil if pos.nil?

      # Count newlines before start position
      prefix = @input.b[0, pos]
      line = prefix.count("\n") + 1

      # Find last newline position
      last_newline = prefix.rindex("\n")
      col = last_newline ? (pos - last_newline) : (pos + 1)

      [line, col]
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
end
