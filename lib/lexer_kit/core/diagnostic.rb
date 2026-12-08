# frozen_string_literal: true

module LexerKit
  module Core
    # Diagnostic holds error information with position and notes.
    # It can render a human-readable error message with source context.
    class Diagnostic
      attr_reader :level, :message, :span, :notes

      LEVEL_LABELS = {
        error: "error",
        warning: "warning",
        note: "note"
      }.freeze

      LEVEL_COLORS = {
        error: "\e[1;31m",    # bold red
        warning: "\e[1;33m",  # bold yellow
        note: "\e[1;36m"      # bold cyan
      }.freeze

      RESET = "\e[0m"
      BOLD = "\e[1m"
      BLUE = "\e[34m"

      # @param level [Symbol] :error, :warning, or :note
      # @param message [String] main error message
      # @param span [Span] location in source
      # @param notes [Array<String>, nil] additional notes
      def initialize(level:, message:, span:, notes: nil)
        @level = level
        @message = message
        @span = span
        @notes = notes&.freeze
      end

      # Render the diagnostic with source context
      # @param source [Source]
      # @param color [Boolean] enable ANSI colors
      # @return [String]
      def render(source, color: $stdout.tty?)
        lines = []
        line_num, col = source.line_col(@span.start)

        # Header: filename:line:col: level: message
        loc = source.filename ? "#{source.filename}:" : ""
        loc += "#{line_num}:#{col}"

        if color
          level_str = "#{LEVEL_COLORS[@level]}#{LEVEL_LABELS[@level]}#{RESET}"
          lines << "#{BOLD}#{loc}:#{RESET} #{level_str}: #{BOLD}#{@message}#{RESET}"
        else
          lines << "#{loc}: #{LEVEL_LABELS[@level]}: #{@message}"
        end

        # Source line
        line_content = source.line_slice(line_num)
        if line_content
          line_num_str = line_num.to_s
          gutter_width = line_num_str.length

          # Line number gutter
          shown = printable(line_content)
          lines << if color
                     " #{BLUE}#{line_num_str} |#{RESET} #{shown}"
                   else
                     " #{line_num_str} | #{shown}"
                   end

          # Caret line. col is a byte column: count the characters before it and under the span,
          # as the line is shown.
          highlighted = line_content.byteslice(col - 1, [@span.len, line_content.bytesize - col + 1].min) || ""
          highlight_len = [char_count(highlighted), 1].max
          carets = "^" + ("~" * (highlight_len - 1)) # rubocop:disable Style/StringConcatenation
          padding = " " * char_count(line_content.byteslice(0, col - 1) || "")

          lines << if color
                     " #{' ' * gutter_width} #{BLUE}|#{RESET} #{padding}#{LEVEL_COLORS[@level]}#{carets}#{RESET}"
                   else
                     " #{' ' * gutter_width} | #{padding}#{carets}"
                   end
        end

        # Notes
        @notes&.each do |note|
          lines << if color
                     "       #{BOLD}note:#{RESET} #{note}"
                   else
                     "       note: #{note}"
                   end
        end

        lines.join("\n")
      end

      def to_s
        "#{LEVEL_LABELS[@level]}: #{@message} at #{@span}"
      end

      def inspect
        "#<LexerKit::Core::Diagnostic #{@level} #{@span}: #{@message.inspect}>"
      end

      private

      # The characters of text as it is shown: an invalid byte is one replacement character.
      def char_count(text)
        printable(text).length
      end

      # The line as valid UTF-8, so that it joins the UTF-8 header and notes. A line in another
      # encoding (UTF-16, Shift_JIS, or BINARY such as a DSL file read with binread) beside a
      # non-ASCII message would raise Encoding::CompatibilityError. Invalid bytes are replaced,
      # also in a UTF-8 line, so that the result is a valid String and carets count what is shown.
      def printable(line)
        return line.scrub if line.encoding == Encoding::UTF_8
        return line if line.ascii_only?
        return line.dup.force_encoding(Encoding::UTF_8).scrub if line.encoding == Encoding::BINARY

        line.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
    end
  end
end
