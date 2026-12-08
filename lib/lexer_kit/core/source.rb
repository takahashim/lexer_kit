# frozen_string_literal: true

module LexerKit
  module Core
    # Source holds the input byte sequence and optional filename.
    # It provides line/column conversion for diagnostics.
    class Source
      attr_reader :bytes, :filename

      # @param input [String] input string (kept for char conversion, and as BINARY for byte operations).
      #   The caller's String is not frozen: an unfrozen input is copied.
      # @param filename [String, nil] optional filename for diagnostics
      def initialize(input, filename: nil)
        @original_string = input.frozen? ? input : input.dup.freeze
        @bytes = input.dup.force_encoding(Encoding::BINARY).freeze
        @filename = filename&.freeze
        @line_starts = nil
      end

      # The bytes [start, start + len) as a String in the input's encoding (docs/semantics.ja.md 7).
      # A boundary inside a character gives a String whose encoding is not valid.
      # @return [String]
      def token_text(start, len)
        @original_string.byteslice(start, len)
      end

      # Length in bytes
      # @return [Integer]
      def length
        @bytes.bytesize
      end

      alias size length

      # Build line index (explicit, not automatic)
      # Call this before using line_col or line_slice on large inputs
      # @return [self]
      def line_index!
        return self if @line_starts

        @line_starts = [0]
        pos = 0
        while pos < @bytes.bytesize
          byte = @bytes.getbyte(pos)
          if byte == 0x0A # LF
            @line_starts << (pos + 1)
          end
          pos += 1
        end
        @line_starts.freeze
        self
      end

      # Convert byte offset to line and column (1-based)
      # Builds line index if not already built
      # @param byte_offset [Integer]
      # @return [Array(Integer, Integer)] [line, column]
      def line_col(byte_offset)
        line_index! unless @line_starts

        # Binary search for line
        line = @line_starts.bsearch_index { |start| start > byte_offset }
        line ||= @line_starts.length
        line_start = @line_starts[line - 1]
        col = byte_offset - line_start + 1

        [line, col]
      end

      # Get the content of a specific line (1-based), in the input's encoding
      # @param line [Integer] line number (1-based)
      # @return [String, nil]
      def line_slice(line)
        line_index! unless @line_starts
        return nil if line < 1 || line > @line_starts.length

        start = @line_starts[line - 1]
        if line < @line_starts.length
          # Not the last line
          end_pos = @line_starts[line]
          content = @original_string.byteslice(start, end_pos - start)
          # Remove trailing newline
          content.chomp
        else
          # Last line
          @original_string.byteslice(start, @bytes.bytesize - start)
        end
      end

      # Get the number of lines
      # @return [Integer]
      def line_count
        line_index! unless @line_starts
        @line_starts.length
      end

      # Create a span for the given range
      # @param start [Integer] start byte offset
      # @param len [Integer] length
      # @return [Span]
      def span(start, len)
        Span.new(start, len)
      end

      # Extract text for a span, in the input's encoding (as token_text)
      # @param span [Span]
      # @return [String]
      def text(span)
        span.slice(@original_string)
      end

      # Get the span covering an entire line (1-based)
      # @param line [Integer] line number (1-based)
      # @return [Span]
      def span_for_line(line)
        line_index! unless @line_starts

        line = [line, 1].max
        return Span.new(0, 0) if line > @line_starts.length

        start = @line_starts[line - 1]
        line_end = if line < @line_starts.length
                     # Not the last line - span up to (but not including) newline
                     @line_starts[line] - 1
                   else
                     # Last line
                     @bytes.bytesize
                   end
        Span.new(start, line_end - start)
      end

      # Convert character index to byte offset.
      # For BINARY input, returns char_index directly (O(1)).
      # For other encodings (e.g. UTF-8), computes byte offset (O(n), error paths only).
      # @param char_index [Integer] character position (0-based)
      # @return [Integer] byte offset
      def byte_offset_for_char_index(char_index)
        if @original_string.encoding == Encoding::BINARY
          char_index
        else
          @original_string[0...char_index].bytesize
        end
      end

      # Get the span for a character index.
      # For BINARY input, O(1). For other encodings, O(n) (error paths only).
      # @param char_index [Integer] character position (0-based)
      # @param len [Integer] character length (default: 1)
      # @return [Span]
      def span_for_char_index(char_index, len: 1)
        byte_start = byte_offset_for_char_index(char_index)
        byte_end = byte_offset_for_char_index(char_index + len)
        Span.new(byte_start, byte_end - byte_start)
      end

      def inspect
        filename_str = @filename ? " #{@filename.inspect}" : ""
        "#<LexerKit::Core::Source#{filename_str} #{length} bytes>"
      end
    end
  end
end
