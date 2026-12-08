# frozen_string_literal: true

module LexerKit
  # Runner coordinates program, stream, and source for token processing.
  # It provides a high-level interface for lexing with full Token support.
  #
  # Runner has the same interface as LexStream (duck-typing compatible)
  # plus additional methods for Token creation.
  #
  # Created via CompiledProgram#stream(input, filename:).
  class Runner
    attr_reader :program, :stream

    # @api private
    # Use CompiledProgram#stream instead
    def initialize(program, lex_stream, filename: nil)
      @program = program
      @stream = lex_stream
      @filename = filename
      @source = nil # lazy
    end

    # Delegate basic stream operations
    def eof?     = @stream.eof?
    def token_id = @stream.token_id
    def start    = @stream.start
    def len      = @stream.len
    def input    = @stream.input

    # The modes still open at the end of the input: the names of the mode stack, current mode
    # last, without the default mode at its bottom (docs/semantics.ja.md 5). Empty if every mode
    # pushed was popped.
    # @return [Array<Symbol>]
    def end_modes
      @stream.end_mode_ids.map { |id| @program.mode_names.fetch(id) }
    end

    # The name of the scan_until whose close the input ended before, or nil.
    # @return [Symbol, nil]
    def unclosed
      id = @stream.unclosed_token_id
      id && @program.token_name(id)
    end

    # Advance to next token, returns self for chaining
    def advance
      @stream.advance
      self
    end

    # Token name lookup (via program for correctness)
    def token_name(id = nil)
      id ||= token_id
      return nil if id.nil? || id < 0

      @program.token_name(id)
    end

    # Text extraction
    def text
      return nil if eof?

      s = start
      l = len
      return nil if s.nil? || l.nil?

      input.byteslice(s, l)
    end

    # Error detection (uses constant, no @program needed)
    def error?(id = nil)
      id ||= token_id
      return false if id.nil? || id < 0

      id == LexerKit::INVALID_TOKEN_ID
    end

    # Create Token object (lazy Source creation)
    def make_token
      return nil if eof?

      tok_id = token_id
      s = start
      l = len
      return nil if tok_id.nil? || s.nil? || l.nil?

      @source ||= Core::Source.new(input, filename: @filename)
      Core::Token.new(
        id: tok_id,
        name: @program.token_name(tok_id),
        start: s,
        len: l,
        source: @source,
        meta: @program.token_meta[tok_id]
      )
    end

    # Line/col for current position
    def line_col
      return nil if eof?

      s = start
      return nil if s.nil?

      @source ||= Core::Source.new(input, filename: @filename)
      @source.line_col(s)
    end

    # Peek operations (delegate to stream)
    def peek_token_id(n = 1) = @stream.peek_token_id(n)
    def peek_start(n = 1)    = @stream.peek_start(n)
    def peek_len(n = 1)      = @stream.peek_len(n)

    def peek_token_name(n = 1)
      id = peek_token_id(n)
      return nil if id.nil? || id < 0

      @program.token_name(id)
    end

    def peek_text(n = 1)
      s = peek_start(n)
      l = peek_len(n)
      return nil if s.nil? || l.nil?

      input.byteslice(s, l)
    end
  end
end
