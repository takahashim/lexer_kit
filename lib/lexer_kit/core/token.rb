# frozen_string_literal: true

module LexerKit
  module Core
    # Token represents a lexed token with position and optional location info.
    # Line and column are lazily computed to minimize overhead.
    class Token
      attr_reader :id, :name, :start, :len, :meta

      # @param id [Integer] token ID
      # @param name [Symbol] token name
      # @param start [Integer] start byte offset
      # @param len [Integer] length in bytes
      # @param source [Source] source object for location lookup
      # @param error_token_id [Integer, nil] ID of error token for error? check
      # @param meta [Hash, nil] optional metadata for this token
      def initialize(id:, name:, start:, len:, source:, error_token_id: nil, meta: nil)
        @id = id
        @name = name
        @start = start
        @len = len
        @source = source
        @error_token_id = error_token_id
        @meta = meta || {}
        @line = nil
        @col = nil
      end

      # Alias for name (compatibility with other tools)
      # @return [Symbol]
      alias type name

      # Get the token text
      # @return [String]
      def text
        @source.bytes.byteslice(@start, @len)
      end

      # Get the line number (1-based, lazily computed)
      # @return [Integer]
      def line
        @line ||= @source.line_col(@start)[0]
      end

      # Get the column number (1-based, lazily computed)
      # @return [Integer]
      def col
        @col ||= @source.line_col(@start)[1]
      end

      # Get the span object
      # @return [Span]
      def span
        @span ||= Span.new(@start, @len)
      end

      # Check if this is an error token
      # @return [Boolean]
      def error?
        @error_token_id && @id == @error_token_id
      end

      # Create a Diagnostic from this token
      # @param message [String] error message
      # @param level [Symbol] :error, :warning, or :note
      # @param notes [Array<String>, nil] additional notes
      # @return [Diagnostic]
      def to_diagnostic(message, level: :error, notes: nil)
        Diagnostic.new(
          level: level,
          message: message,
          span: span,
          notes: notes
        )
      end

      # Render diagnostic with source context
      # @param message [String] error message
      # @param level [Symbol] :error, :warning, or :note
      # @param notes [Array<String>, nil] additional notes
      # @param color [Boolean] enable ANSI colors
      # @return [String]
      def render_diagnostic(message, level: :error, notes: nil, color: $stdout.tty?)
        to_diagnostic(message, level: level, notes: notes).render(@source, color: color)
      end

      def ==(other)
        return false unless other.is_a?(Token)

        @name == other.name && @start == other.start && @len == other.len
      end

      def eql?(other)
        self == other
      end

      def hash
        [@name, @start, @len].hash
      end

      def to_h
        {
          id: @id,
          name: @name,
          text: text,
          start: @start,
          len: @len,
          line: line,
          col: col
        }
      end

      def to_s
        "#{@name}(#{text.inspect})"
      end

      def inspect
        "#<LexerKit::Core::Token #{@name} #{@start}:#{@len} #{text.inspect}>"
      end
    end
  end
end
