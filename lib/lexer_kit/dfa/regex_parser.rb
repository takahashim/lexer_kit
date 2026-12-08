# frozen_string_literal: true

module LexerKit
  module DFA
    # RegexParser parses a subset of regular expressions into an AST.
    # Supported features:
    # - Literal characters
    # - Character classes: [a-z], [^abc], ., \d, \w, \s, \D, \W, \S
    # - Quantifiers: *, +, ?, {n}, {n,}, {n,m}
    # - Alternation: |
    # - Grouping: (), (?:...)
    # - Escapes: \\, \., \[, etc.
    class RegexParser
      # Include AST types from RegexAST module
      include RegexAST

      # Byte ranges of the class escapes \d, \w and \s (ASCII only)
      CLASS_ESCAPES = {
        "d" => [[0x30, 0x39]],
        "w" => [[0x30, 0x39], [0x41, 0x5A], [0x61, 0x7A], [0x5F, 0x5F]],
        "s" => [[0x09, 0x0D], [0x20, 0x20]]
      }.freeze

      def initialize(source)
        @source = source.is_a?(Regexp) ? source.source : source
        @pos = 0
      end

      def parse
        result = parse_alternation
        error("unexpected character at position #{@pos}") unless eof?

        result
      end

      private

      def error(message)
        source = Core::Source.new(@source)
        raise LexerKit::ParseError.new(message, source: source, position: @pos)
      end

      def parse_alternation
        start_pos = @pos
        children = [parse_concat]

        while peek == "|"
          advance
          children << parse_concat
        end

        return children[0] if children.length == 1

        Alternation.new(children: children, meta: meta_for_children(children, start_pos, @pos))
      end

      def parse_concat
        start_pos = @pos
        children = []

        while !eof? && peek != "|" && peek != ")"
          children << parse_quantified
        end

        case children.length
        when 0 then Literal.new(byte: nil, meta: nil) # empty
        when 1 then children[0]
        else Concat.new(children: children, meta: meta_for_children(children, start_pos, @pos))
        end
      end

      def parse_quantified
        start_pos = @pos
        child = parse_atom

        case peek
        when "*"
          advance
          greedy = peek != "?"
          advance if peek == "?"
          Quantifier.new(child: child, min: 0, max: nil, greedy: greedy, meta: meta_for_span(start_pos, @pos))
        when "+"
          advance
          greedy = peek != "?"
          advance if peek == "?"
          Quantifier.new(child: child, min: 1, max: nil, greedy: greedy, meta: meta_for_span(start_pos, @pos))
        when "?"
          advance
          greedy = peek != "?"
          advance if peek == "?"
          Quantifier.new(child: child, min: 0, max: 1, greedy: greedy, meta: meta_for_span(start_pos, @pos))
        when "{"
          parse_counted_quantifier(child, start_pos)
        else
          child
        end
      end

      def parse_counted_quantifier(child, start_pos)
        advance # skip {
        brace_pos = @pos - 1
        min = parse_number
        max = min

        if peek == ","
          advance
          max = peek == "}" ? nil : parse_number
        end

        # Ruby reads {} and {,} as literal text: refuse them rather than read them as a count.
        if min.nil? && max.nil?
          text = @source[brace_pos...@pos]
          text += "}" if peek == "}"
          error("#{text} has no count at position #{brace_pos}")
        end
        expect("}")
        min ||= 0
        greedy = peek != "?"
        advance if peek == "?"

        Quantifier.new(child: child, min: min, max: max, greedy: greedy, meta: meta_for_span(start_pos, @pos))
      end

      # The number at the current position, or nil if there are no digits.
      def parse_number
        start = @pos
        advance while peek =~ /\d/
        @source[start...@pos].to_i unless @pos == start
      end

      def parse_atom
        start_pos = @pos
        case peek
        when "("
          advance
          # Check for non-capturing group (?:...) or other extensions
          if peek == "?"
            advance
            case peek
            when ":"
              # Non-capturing group (?:...) - same as regular group for DFA
              advance
              result = parse_alternation
              expect(")")
              Group.new(child: result, meta: meta_for_span(start_pos, @pos))
            else
              # Other extensions like (?=...), (?!...) etc - not supported
              error("unsupported group extension (?#{peek}) at position #{@pos}")
            end
          else
            # Regular capturing group
            result = parse_alternation
            expect(")")
            Group.new(child: result, meta: meta_for_span(start_pos, @pos))
          end
        when "["
          parse_char_class
        when "\\"
          parse_escape(start_pos)
        when "."
          advance
          Any.new(meta: meta_for_span(start_pos, @pos, literal_text: "."))
        when "^", "$"
          # A token is matched where the previous one ended: a line anchor has no meaning there
          error("anchor #{peek} is not supported at position #{@pos}")
        when nil, "|", ")", "*", "+", "?", "{"
          error("unexpected '#{peek}' at position #{@pos}")
        else
          # Handle multi-byte UTF-8 characters
          char = peek
          advance
          bytes = char.bytes
          if bytes.size == 1
            make_literal_node(bytes[0], meta_for_span(start_pos, @pos, literal_text: char, codepoint: bytes[0], bytes: bytes))
          else
            # Multi-byte UTF-8: create concatenation of literals
            # Note: case folding only applies to ASCII letters, so UTF-8 bytes are unchanged
            meta = meta_for_span(start_pos, @pos, literal_text: char, codepoint: char.ord, bytes: bytes)
            Concat.new(children: bytes.map { |b| Literal.new(byte: b, meta: nil) }, meta: meta)
          end
        end
      end

      def parse_char_class
        start_pos = @pos
        advance # skip [
        negated = peek == "^"
        advance if negated

        collector = CharClassCollector.new

        while peek && peek != "]"
          start_item = parse_char_class_item

          if start_item[:type] == :ranges
            start_item[:value].each { |lo, hi| collector.add_range({ type: :byte, value: lo }, { type: :byte, value: hi }) }
          elsif range_follows?
            advance # skip -
            end_item = parse_char_class_item
            collector.add_range(start_item, end_item)
          else
            collector.add_item(start_item)
          end
        end

        expect("]")
        meta = meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos])
        collector.to_ast(negated: negated, meta: meta)
      rescue ArgumentError => e
        error(e.message)
      end

      def range_follows?
        peek == "-" && @source[@pos + 1] != "]"
      end

      def parse_char_class_item
        error("POSIX bracket expressions like [[:alpha:]] are not supported") if peek == "[" && @source[@pos + 1] == ":"
        error("nested character classes are not supported; escape [ as \\[") if peek == "["
        error("character class intersection (&&) is not supported") if peek == "&" && @source[@pos + 1] == "&"

        if peek == "\\"
          advance
          if CLASS_ESCAPES.key?(peek)
            ranges = CLASS_ESCAPES[peek]
            advance
            return { type: :ranges, value: ranges }
          end
          error("\\#{peek} is not supported inside a character class") if %w[D W S].include?(peek)

          bytes = parse_escape_char
          if bytes.length == 1
            return { type: :byte, value: bytes[0] }
          end

          codepoint = bytes.pack("C*").force_encoding("UTF-8").ord
          return { type: :codepoint, value: codepoint }
        end

        char = peek
        advance
        bytes = char.bytes
        if bytes.length == 1
          { type: :byte, value: bytes[0] }
        else
          { type: :codepoint, value: char.ord }
        end
      end

      def parse_escape(start_pos)
        advance # skip \

        case peek
        when "d"
          advance
          CharClass.new(ranges: [[0x30, 0x39]], negated: false, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos]))
        when "D"
          advance
          CharClass.new(ranges: [[0x30, 0x39]], negated: true, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos]))
        when "w"
          advance
          CharClass.new(ranges: [[0x30, 0x39], [0x41, 0x5A], [0x61, 0x7A], [0x5F, 0x5F]], negated: false,
                        meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos]))
        when "W"
          advance
          CharClass.new(ranges: [[0x30, 0x39], [0x41, 0x5A], [0x61, 0x7A], [0x5F, 0x5F]], negated: true,
                        meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos]))
        when "s"
          advance
          CharClass.new(ranges: [[0x09, 0x0D], [0x20, 0x20]], negated: false,
                        meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos])) # \t\n\v\f\r and space
        when "S"
          advance
          CharClass.new(ranges: [[0x09, 0x0D], [0x20, 0x20]], negated: true,
                        meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos]))
        when "n"
          advance
          Literal.new(byte: 0x0A, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x0A, bytes: [0x0A])) # newline
        when "r"
          advance
          Literal.new(byte: 0x0D, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x0D, bytes: [0x0D])) # carriage return
        when "t"
          advance
          Literal.new(byte: 0x09, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x09, bytes: [0x09])) # tab
        when "v"
          advance
          Literal.new(byte: 0x0B, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x0B, bytes: [0x0B])) # vertical tab
        when "f"
          advance
          Literal.new(byte: 0x0C, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x0C, bytes: [0x0C])) # form feed
        when "0"
          advance
          Literal.new(byte: 0x00, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x00, bytes: [0x00])) # null
        when "b"
          advance
          Literal.new(byte: 0x08, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: 0x08, bytes: [0x08])) # backspace
        when "x"
          advance
          hex = consume_hex_digits(2)
          Literal.new(byte: hex, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: hex, bytes: [hex]))
        when "u"
          advance
          codepoint = consume_hex_digits(4)
          # Convert Unicode codepoint to UTF-8 byte sequence
          utf8_bytes = [codepoint].pack("U").bytes
          if utf8_bytes.size == 1
            Literal.new(byte: utf8_bytes[0], meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: codepoint, bytes: utf8_bytes))
          else
            # Multi-byte UTF-8: create concatenation of literals
            meta = meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: codepoint, bytes: utf8_bytes)
            Concat.new(children: utf8_bytes.map { |b| Literal.new(byte: b, meta: nil) }, meta: meta)
          end
        when nil
          error("unexpected end of pattern after \\")
        else
          unsupported_escape! if peek.match?(/[0-9A-Za-z]/)
          char = peek
          advance
          bytes = char.bytes
          meta = meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: char.ord, bytes: bytes)
          if bytes.size == 1
            Literal.new(byte: bytes[0], meta: meta)
          else
            Concat.new(children: bytes.map { |b| Literal.new(byte: b, meta: nil) }, meta: meta)
          end
        end
      end

      # A letter or digit escape that is not listed above: an anchor (\A, \z), a backreference
      # (\1), \h, \p{...} and so on. Reading it as the plain character would change the pattern.
      def unsupported_escape!
        error("unsupported escape \\#{peek} at position #{@pos}")
      end

      def consume_hex_digits(count)
        digits = +""
        count.times do
          error("expected hex digit at position #{@pos}") unless peek =~ /[0-9a-fA-F]/

          digits << peek
          advance
        end
        digits.to_i(16)
      end

      # Returns an array of bytes (for multi-byte UTF-8 support)
      def parse_escape_char
        case peek
        when "n"
          advance
          [0x0A] # newline
        when "r"
          advance
          [0x0D] # carriage return
        when "t"
          advance
          [0x09] # tab
        when "v"
          advance
          [0x0B] # vertical tab
        when "f"
          advance
          [0x0C] # form feed
        when "0"
          advance
          [0x00] # null
        when "b"
          advance
          [0x08] # backspace
        when "x"
          advance
          [consume_hex_digits(2)]
        when "u"
          advance
          codepoint = consume_hex_digits(4)
          [codepoint].pack("U").bytes
        when nil then error("unexpected end of pattern after \\")
        else
          unsupported_escape! if peek.match?(/[0-9A-Za-z]/)
          char = peek
          advance
          char.bytes
        end
      end

      def peek
        @source[@pos]
      end

      def advance
        @pos += 1
      end

      def expect(char)
        if peek != char
          error("expected '#{char}' at position #{@pos}, got '#{peek}'")
        end

        advance
      end

      def eof?
        @pos >= @source.length
      end

      # Create a literal node for a single byte
      def make_literal_node(byte, meta)
        Literal.new(byte: byte, meta: meta)
      end

      def meta_for_span(start_pos, end_pos, literal_text: nil, codepoint: nil, bytes: nil)
        Meta.new(
          span: [@source[0...start_pos].bytesize, @source[0...end_pos].bytesize],
          literal_text: literal_text,
          codepoint: codepoint,
          bytes: bytes
        )
      end

      def meta_for_children(children, start_pos, end_pos)
        return nil if children.empty?

        meta_for_span(start_pos, end_pos)
      end
    end
  end
end
