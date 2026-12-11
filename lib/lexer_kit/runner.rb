# frozen_string_literal: true

module LexerKit
  # Runner coordinates program, stream, and source for token processing.
  # It provides a high-level interface for lexing with full Token support.
  #
  # Runner has LexStream's reading and peek methods (duck-typing compatible)
  # plus additional methods for Token creation. #line_col and #line_col_at take
  # no column unit, unlike LexStream's: the unit is the Runner's #column.
  #
  # Created via CompiledProgram#stream(input, filename:, column:).
  class Runner
    attr_reader :program, :stream, :input

    # What a column of #line_col and #line_col_at counts (docs/dsl_reference.ja.md)
    COLUMN_UNITS = { byte: 0, char: 1 }.freeze

    # @return [Symbol] :byte or :char
    attr_reader :column

    # @api private
    # Use CompiledProgram#stream instead
    def initialize(program, lex_stream, filename: nil, column: :byte)
      @program = program
      @stream = lex_stream
      # Frozen (CompiledProgram#stream), so the stream's input for good: one native call fewer per #text
      @input = lex_stream.input
      @filename = filename
      @column = column
      @column_unit = COLUMN_UNITS.fetch(column) do
        raise ArgumentError, "column must be :byte or :char, not #{column.inspect}"
      end
      @source = nil # lazy
    end

    # Delegate basic stream operations
    def eof?     = @stream.eof?
    def token_id = @stream.token_id
    def start    = @stream.start
    def len      = @stream.len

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
      id ||= @stream.token_id
      return nil if id.nil? || id < 0

      @program.token_name(id)
    end

    # The current token's text, in the input's encoding, or nil at the end.
    def text
      s = @stream.start # nil at the end
      s && @input.byteslice(s, @stream.len)
    end

    # Error detection (uses constant, no @program needed)
    def error?(id = nil)
      id ||= @stream.token_id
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

    # The line and column (from 1) where the current token starts, or nil at the end.
    # The column counts bytes or characters, as `column:` of CompiledProgram#stream.
    # @return [Array(Integer, Integer), nil]
    def line_col
      @stream.line_col(@column_unit)
    end

    # The line and column (from 1) of a byte offset in the input, from 0 to its bytesize.
    # The offset of the end of the input gives the position after its last character.
    # @param byte_offset [Integer]
    # @return [Array(Integer, Integer)]
    # @raise [IndexError] if the offset is outside the input
    def line_col_at(byte_offset)
      @stream.line_col_at(byte_offset, @column_unit)
    end

    # Peek operations (delegate to stream)
    def peek_token_id(n = 1) = @stream.peek_token_id(n)
    def peek_start(n = 1)    = @stream.peek_start(n)
    def peek_len(n = 1)      = @stream.peek_len(n)

    def peek_token_name(n = 1)
      id = @stream.peek_token_id(n)
      return nil if id.nil? || id < 0

      @program.token_name(id)
    end

    def peek_text(n = 1)
      s = peek_start(n)
      l = peek_len(n)
      return nil if s.nil? || l.nil?

      @input.byteslice(s, l)
    end
  end
end
