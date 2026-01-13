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
      # Parse error with source location for diagnostics
      class ParseError < Core::DiagnosticError
        attr_reader :position

        def initialize(message, source: nil, position: nil)
          @position = position # character position (codepoint-based)
          span = source.span_for_char_index(position) if source && position
          super(message, source: source, span: span)
        end
      end

      # Include AST types from RegexAST module
      include RegexAST

      def initialize(source, case_insensitive: false)
        @source = source.is_a?(Regexp) ? source.source : source
        @pos = 0
        @case_insensitive = case_insensitive
      end

      def parse
        result = parse_alternation
        error("unexpected character at position #{@pos}") unless eof?

        result
      end

      private

      def error(message)
        source = Core::Source.new(@source)
        raise ParseError.new(message, source: source, position: @pos)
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
        min = parse_number
        max = min

        if peek == ","
          advance
          max = peek == "}" ? nil : parse_number
        end

        expect("}")
        greedy = peek != "?"
        advance if peek == "?"

        Quantifier.new(child: child, min: min, max: max, greedy: greedy, meta: meta_for_span(start_pos, @pos))
      end

      def parse_number
        start = @pos
        advance while peek =~ /\d/
        @source[start...@pos].to_i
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
          # Anchors - not supported in DFA, just skip
          advance
          Literal.new(byte: nil, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos]))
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

        byte_ranges = []
        codepoint_ranges = []

        while peek && peek != "]"
          start_item = parse_char_class_item

          if peek == "-" && @source[@pos + 1] != "]"
            advance # skip -
            end_item = parse_char_class_item

            if start_item[:type] != end_item[:type]
              error("mixed byte and multibyte range in char class")
            end

            if start_item[:type] == :byte
              case_fold_range(start_item[:value], end_item[:value]).each do |r|
                byte_ranges << r
              end
            else
              start_cp = start_item[:value]
              end_cp = end_item[:value]
              error("invalid multibyte range") if start_cp > end_cp
              codepoint_ranges << [start_cp, end_cp]
            end
          elsif start_item[:type] == :byte
            case_fold_byte(start_item[:value]).each { |fb| byte_ranges << [fb, fb] }
          else
            codepoint_ranges << [start_item[:value], start_item[:value]]
          end
        end

        expect("]")
        meta = meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos])

        if negated && codepoint_ranges.any?
          error("negated char class with multibyte is not supported")
        end

        ascii_ast = nil
        ascii_ast = CharClass.new(ranges: byte_ranges, negated: negated, meta: meta) if byte_ranges.any? || negated

        if codepoint_ranges.any?
          utf8_ast = Utf8Range.ast_for_ranges(codepoint_ranges)
          utf8_ast = utf8_ast.with(meta: meta) if utf8_ast.respond_to?(:with)
          return utf8_ast unless ascii_ast

          return Alternation.new(children: [ascii_ast, utf8_ast], meta: meta)
        end

        ascii_ast || CharClass.new(ranges: [], negated: negated, meta: meta)
      end

      def parse_char_class_item
        if peek == "\\"
          advance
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
          byte = peek.ord
          advance
          Literal.new(byte: byte, meta: meta_for_span(start_pos, @pos, literal_text: @source[start_pos...@pos], codepoint: byte, bytes: [byte]))
        end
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
        when "n" then advance; [0x0A] # newline
        when "r" then advance; [0x0D] # carriage return
        when "t" then advance; [0x09] # tab
        when "v" then advance; [0x0B] # vertical tab
        when "f" then advance; [0x0C] # form feed
        when "0" then advance; [0x00] # null
        when "b" then advance; [0x08] # backspace
        when "x" then advance; [consume_hex_digits(2)]
        when "u"
          advance
          codepoint = consume_hex_digits(4)
          [codepoint].pack("U").bytes
        when nil then error("unexpected end of pattern after \\")
        else
          byte = peek.ord
          advance
          [byte]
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

      # Case folding helpers for ASCII letters
      def ascii_letter?(byte)
        byte.between?(0x41, 0x5A) || byte.between?(0x61, 0x7A)
      end

      def case_fold_byte(byte)
        return [byte] unless @case_insensitive && ascii_letter?(byte)

        # Return both upper and lower case
        if byte.between?(0x41, 0x5A) # A-Z
          [byte, byte + 32] # Add lowercase
        else # a-z
          [byte - 32, byte] # Add uppercase
        end
      end

      # Create a node that matches a byte with case folding
      def make_literal_node(byte, meta)
        if @case_insensitive && ascii_letter?(byte)
          bytes = case_fold_byte(byte)
          CharClass.new(ranges: bytes.map { |b| [b, b] }, negated: false, meta: meta)
        else
          Literal.new(byte: byte, meta: meta)
        end
      end

      # Expand a range for case-insensitive matching
      def case_fold_range(from, to)
        return [[from, to]] unless @case_insensitive

        ranges = [[from, to]]

        # Check if range overlaps with A-Z (0x41-0x5A)
        if from <= 0x5A && to >= 0x41
          upper_start = [from, 0x41].max
          upper_end = [to, 0x5A].min
          # Add corresponding lowercase range
          ranges << [upper_start + 32, upper_end + 32]
        end

        # Check if range overlaps with a-z (0x61-0x7A)
        if from <= 0x7A && to >= 0x61
          lower_start = [from, 0x61].max
          lower_end = [to, 0x7A].min
          # Add corresponding uppercase range
          ranges << [lower_start - 32, lower_end - 32]
        end

        ranges.uniq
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
