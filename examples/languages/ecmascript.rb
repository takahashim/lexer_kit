#!/usr/bin/env ruby
# frozen_string_literal: true

# ECMAScript Lexer
#
# A comprehensive lexer for ECMAScript (JavaScript) based on the ES2020 specification.
# This lexer covers most of the language syntax with the following design decisions:
#
# ## Design Policy
#
# 1. **No Regex Literals**: The `/` character is always treated as a division operator.
#    In ECMAScript, distinguishing `/pattern/` (regex) from `a / b` (division) requires
#    parser context. This lexer takes the simple approach of treating `/` as division only.
#    If you need regex literals, handle them at the parser level.
#
# 2. **Template Literals**: Supports basic template literals but NOT interpolation `${...}`.
#    Full interpolation support would require TemplateHead/TemplateMiddle/TemplateTail
#    tokens with parser cooperation. The lexer treats template literals as a single token.
#
# 3. **Unicode Identifiers**: Supports common Unicode scripts in identifiers including
#    Latin Extended, Greek, Cyrillic, Hebrew, Arabic, Thai, CJK, Japanese, Korean,
#    and Emoji. This is not strict ID_Start/ID_Continue compliance but covers
#    practical use cases.
#
# 4. **Hashbang Comments**: The lexer recognizes `#!` at any position, but ES spec
#    requires it to be at the very start of the source. Position validation should
#    be done at the parser level.
#
# 5. **Known Limitations**:
#    - U+2028/U+2029 (LS/PS) in strings: LexerKit doesn't support lookahead, so these
#      line terminators may be accepted in string literals (ES forbids them raw).
#    - Strict mode escape validation: \0 followed by digit is accepted (ES strict forbids).
#
# ## Covered Features
#
# - All ES2020 keywords and reserved words
# - All operators and punctuators
# - String literals with ES-compliant escape sequences (including line continuation)
# - Template literals (without interpolation)
# - Numeric literals: decimal, hex, octal, binary, BigInt, numeric separators (ES2020)
# - Full Unicode whitespace and line terminator support (including U+2028/U+2029)
# - Comments: line (//) and block (/* */)
# - Hashbang comments (#!/usr/bin/env node)
# - Private identifiers (#privateField)
#
# ## References
#
# - ECMA-262: https://tc39.es/ecma262/
# - Lexical Grammar: https://tc39.es/ecma262/#sec-ecmascript-language-lexical-grammar

LexerKit.build do
  # ============================================================================
  # Comments
  # ============================================================================

  # Hashbang comment
  # LIMITATION: ES spec requires hashbang to be at position 0 of the source.
  # This lexer will match #! anywhere; position validation must be done by parser.
  # Also, hashbang should exclude U+2028/U+2029 but we simplify to just [^\n]
  token :HASHBANG, /\#![^\n]*/

  # Single-line comment
  token :LINE_COMMENT, %r{//[^\n]*}

  # Multi-line comment
  scan_until :BLOCK_COMMENT, open: "/*", close: "*/"

  # ============================================================================
  # Whitespace (ES2020 compliant)
  # ============================================================================

  # WhiteSpace: TAB, VT, FF, SPACE, NBSP, BOM, and Unicode category "Space_Separator"
  # U+0009 TAB, U+000B VT, U+000C FF, U+0020 SPACE, U+00A0 NBSP, U+FEFF BOM
  # U+1680 OGHAM SPACE MARK, U+2000-U+200A various spaces, U+202F NNBSP
  # U+205F MEDIUM MATHEMATICAL SPACE, U+3000 IDEOGRAPHIC SPACE
  ws_ascii = "[\t\v\f \xC2\xA0]"                   # TAB, VT, FF, SPACE, NBSP (U+00A0)
  ws_bom = "\xEF\xBB\xBF"                          # BOM (U+FEFF)
  ws_ogham = "\xE1\x9A\x80"                        # U+1680
  ws_general = "\xE2\x80[\x80-\x8A]"               # U+2000-U+200A
  ws_nnbsp = "\xE2\x80\xAF"                        # U+202F
  ws_mmsp = "\xE2\x81\x9F"                         # U+205F
  ws_ideographic = "\xE3\x80\x80"                  # U+3000
  whitespace_pattern = "(?:#{ws_ascii}|#{ws_bom}|#{ws_ogham}|#{ws_general}|#{ws_nnbsp}|#{ws_mmsp}|#{ws_ideographic})+"
  token :WHITESPACE, Regexp.new(whitespace_pattern.b, Regexp::NOENCODING), skip: true

  # LineTerminator: LF, CR, LS (U+2028), PS (U+2029)
  # Not skipped - may be significant for ASI (Automatic Semicolon Insertion)
  # U+2028 = E2 80 A8, U+2029 = E2 80 A9
  line_term = "\r\n|\r|\n|\xE2\x80\xA8|\xE2\x80\xA9"
  token :LINE_TERMINATOR, Regexp.new(line_term.b, Regexp::NOENCODING)

  # ============================================================================
  # String Literals (ES2020 compliant escape sequences)
  # ============================================================================

  # ES escape sequences:
  # - SingleEscapeCharacter: ' " \ b f n r t v
  # - \0 (null character)
  # - \xHH (hex escape)
  # - \uHHHH (unicode escape)
  # - \u{H...} (unicode code point escape)
  # - LineContinuation: \ followed by LineTerminator
  # - Any other character after \ (matches ES non-strict mode behavior)
  #
  # Note: Strings cannot contain raw LineTerminator (LF, CR, U+2028, U+2029)
  # LIMITATION: U+2028/U+2029 exclusion would require lookahead not supported by LexerKit.
  # This lexer excludes CR/LF but may accept U+2028/U+2029 in strings.

  # String character excluding quote, backslash, and line terminators (CR/LF)
  str_char_dq = "[^\"\\\\\x0A\x0D]"  # For double-quoted
  str_char_sq = "[^'\\\\\x0A\x0D]"   # For single-quoted

  # Escape sequences (ordered by specificity)
  esc_hex = "\\\\x[0-9a-fA-F]{2}"               # \xHH
  esc_unicode4 = "\\\\u[0-9a-fA-F]{4}"          # \uHHHH
  esc_unicode_brace = "\\\\u\\{[0-9a-fA-F]+\\}" # \u{H...}
  esc_line_cont = "\\\\(?:\r\n|\r|\n)"          # Line continuation
  esc_any = "\\\\."                             # Any other escape

  # Combined escape pattern
  esc_seq = "(?:#{esc_hex}|#{esc_unicode4}|#{esc_unicode_brace}|#{esc_line_cont}|#{esc_any})"

  # Double-quoted string
  token :STRING_DOUBLE, Regexp.new("\"(?:#{str_char_dq}|#{esc_seq})*\"".b, Regexp::NOENCODING)

  # Single-quoted string
  token :STRING_SINGLE, Regexp.new("'(?:#{str_char_sq}|#{esc_seq})*'".b, Regexp::NOENCODING)

  # Template literal (no interpolation support - treated as single token)
  # LIMITATION: Does not support `${...}` interpolation. For full support,
  # you would need TemplateHead, TemplateMiddle, TemplateTail tokens with
  # parser cooperation. This lexer treats the entire template as one token.
  # Template literals CAN contain raw line terminators (unlike regular strings)
  token :TEMPLATE_LITERAL, /`(?:[^`\\]|\\.)*`/

  # ============================================================================
  # Numeric Literals (ES2020 Numeric Separators compliant)
  # ============================================================================

  # Numeric separator rules:
  # - Underscore can only appear between digits (not consecutive, not at boundaries)
  # - Pattern: digit+(_digit+)* ensures no __, no leading/trailing _

  # Helper patterns for digits with separators
  dec_digits = "[0-9]+(_[0-9]+)*"              # Decimal digits (for fractions/exponents)
  hex_digits = "[0-9a-fA-F]+(_[0-9a-fA-F]+)*"  # Hex digits
  oct_digits = "[0-7]+(_[0-7]+)*"              # Octal digits
  bin_digits = "[01]+(_[01]+)*"                # Binary digits

  # DecimalIntegerLiteral: 0 | NonZeroDigit (NumericLiteralSeparator? DecimalDigits)?
  # This allows: 0, 1, 12, 123, 1_2, 1_23, 12_34, 1_2_3
  dec_int = "(?:0|[1-9](?:_[0-9]+|[0-9])*)"

  # BigInt literals (must come before regular integers)
  token :BIGINT_HEX, Regexp.new("0[xX]#{hex_digits}n")
  token :BIGINT_OCT, Regexp.new("0[oO]#{oct_digits}n")
  token :BIGINT_BIN, Regexp.new("0[bB]#{bin_digits}n")
  token :BIGINT_DEC, Regexp.new("#{dec_int}n")

  # Floating point (must come before integer to match decimal point)
  # Supports: 3.14, .5, 3., 3.14e10, 3e10, 3E+10, 3e-10
  # Note: No underscore adjacent to decimal point or exponent marker
  exp_part = "[eE][+-]?#{dec_digits}"        # Exponent part

  # DecimalLiteral patterns:
  # 1. IntegerPart . FractionPart? ExponentPart?
  # 2. . FractionPart ExponentPart?
  # 3. IntegerPart ExponentPart
  float_pattern = "(?:#{dec_int}\\.(?:#{dec_digits})?(?:#{exp_part})?|\\.#{dec_digits}(?:#{exp_part})?|#{dec_int}#{exp_part})"
  token :NUMBER_FLOAT, Regexp.new(float_pattern)

  # Hexadecimal integer
  token :NUMBER_HEX, Regexp.new("0[xX]#{hex_digits}")

  # Octal integer (ES6 style)
  token :NUMBER_OCT, Regexp.new("0[oO]#{oct_digits}")

  # Binary integer
  token :NUMBER_BIN, Regexp.new("0[bB]#{bin_digits}")

  # Decimal integer
  token :NUMBER_DEC, Regexp.new(dec_int)

  # ============================================================================
  # Identifiers (with Unicode support)
  # ============================================================================

  # UTF-8 byte patterns for Unicode identifier characters (as strings for concatenation)
  # IMPORTANT: Use double quotes for \x escapes to be interpreted as actual bytes
  #
  # 2-byte UTF-8 (U+0080-U+07FF): Latin Extended, Greek, Cyrillic, Armenian, Hebrew, Arabic, Thai, etc.
  utf8_2byte = "[\xC2-\xDF][\x80-\xBF]"
  # 3-byte UTF-8 patterns for common scripts:
  utf8_3byte = [
    "\xE0[\xA4-\xB7][\x80-\xBF]",                                      # Indic (Devanagari, Bengali, Tamil, etc.)
    "\xE1\x82[\xA0-\xBF]", "\xE1\x83[\x80-\xBF]",                      # Georgian
    "\xE3\x81[\x80-\xBF]", "\xE3\x82[\x80-\x9F]",                      # Hiragana
    "\xE3\x82[\xA0-\xBF]", "\xE3\x83[\x80-\xBF]",                      # Katakana
    "\xE3[\x90-\xBF][\x80-\xBF]", "\xE4[\x80-\xB6][\x80-\xBF]",        # CJK Extension A
    "\xE4[\xB8-\xBF][\x80-\xBF]", "[\xE5-\xE9][\x80-\xBF][\x80-\xBF]", # CJK Unified
    "\xEA[\xB0-\xBF][\x80-\xBF]", "[\xEB-\xEC][\x80-\xBF][\x80-\xBF]", "\xED[\x80-\x9E][\x80-\xBF]", # Hangul
    "\xEF[\xBC-\xBF][\x80-\xBF]",                                      # Fullwidth
    "\xE2[\x98-\x9E][\x80-\xBF]"                                       # Misc Symbols
  ].join("|")
  # 4-byte UTF-8 patterns:
  utf8_4byte = [
    "\xF0[\xA0-\xAA][\x80-\xBF][\x80-\xBF]",   # CJK Extension B+
    "\xF0\x9F[\x8C-\xA7][\x80-\xBF]",           # Emoji
    "\xF0\x9F\x87[\xA0-\xBF]"                   # Flags
  ].join("|")

  # Combined Unicode character pattern
  unicode_char = "(?:#{utf8_2byte}|#{utf8_3byte}|#{utf8_4byte})"

  # Identifier patterns
  id_start = "(?:[a-zA-Z_$]|#{unicode_char})"
  id_continue = "(?:[a-zA-Z0-9_$]|#{unicode_char})"

  # Private identifier (ES2022 class private fields)
  token :PRIVATE_IDENTIFIER, Regexp.new("##{id_start}#{id_continue}*".b, Regexp::NOENCODING)

  # Regular identifier with Unicode support
  token :IDENTIFIER, Regexp.new("#{id_start}#{id_continue}*".b, Regexp::NOENCODING)

  # ============================================================================
  # Keywords and Reserved Words
  # ============================================================================

  # ES2020 Keywords
  define_keywords :await, :break, :case, :catch, :class, :const, :continue
  define_keywords :debugger, :default, :delete, :do, :else, :enum, :export
  define_keywords :extends, :false, :finally, :for, :function, :if, :import
  define_keywords :in, :instanceof, :let, :new, :null, :return, :super
  define_keywords :switch, :this, :throw, :true, :try, :typeof, :undefined
  define_keywords :var, :void, :while, :with, :yield

  # Strict mode reserved words (also reserved in module code)
  define_keywords :implements, :interface, :package, :private, :protected
  define_keywords :public, :static

  # Contextual keywords (not reserved but have special meaning in context)
  # These are handled as identifiers; parser should check context
  # async, as, from, get, meta, of, set, target

  # ============================================================================
  # Punctuators (Operators and Delimiters)
  # ============================================================================

  # Multi-character operators (longest first to ensure correct matching)

  # 4-character
  token :UNSIGNED_RIGHT_SHIFT_ASSIGN, ">>>="

  # 3-character
  token :STRICT_EQUALS,        "==="
  token :STRICT_NOT_EQUALS,    "!=="
  token :UNSIGNED_RIGHT_SHIFT, ">>>"
  token :EXPONENT_ASSIGN,      "**="
  token :LOGICAL_AND_ASSIGN,   "&&="
  token :LOGICAL_OR_ASSIGN,    "||="
  token :NULLISH_ASSIGN,       "??="
  token :SPREAD,               "..."
  token :OPTIONAL_CHAIN,       "?."

  # 2-character
  token :EQUALS,              "=="
  token :NOT_EQUALS,          "!="
  token :LESS_THAN_EQUALS,    "<="
  token :GREATER_THAN_EQUALS, ">="
  token :EXPONENT,            "**"
  token :INCREMENT,           "++"
  token :DECREMENT,           "--"
  token :LEFT_SHIFT,          "<<"
  token :RIGHT_SHIFT,         ">>"
  token :LOGICAL_AND,         "&&"
  token :LOGICAL_OR,          "||"
  token :NULLISH_COALESCE,    "??"
  token :ARROW,               "=>"
  token :ADD_ASSIGN,          "+="
  token :SUB_ASSIGN,          "-="
  token :MUL_ASSIGN,          "*="
  token :DIV_ASSIGN,          "/="
  token :MOD_ASSIGN,          "%="
  token :LEFT_SHIFT_ASSIGN,   "<<="
  token :RIGHT_SHIFT_ASSIGN,  ">>="
  token :BITWISE_AND_ASSIGN,  "&="
  token :BITWISE_OR_ASSIGN,   "|="
  token :BITWISE_XOR_ASSIGN,  "^="

  # 1-character
  token :LEFT_BRACE,    "{"
  token :RIGHT_BRACE,   "}"
  token :LEFT_PAREN,    "("
  token :RIGHT_PAREN,   ")"
  token :LEFT_BRACKET,  "["
  token :RIGHT_BRACKET, "]"
  token :DOT,           "."
  token :SEMICOLON,     ";"
  token :COMMA,         ","
  token :LESS_THAN,     "<"
  token :GREATER_THAN,  ">"
  token :PLUS,          "+"
  token :MINUS,         "-"
  token :ASTERISK,      "*"
  token :SLASH,         "/"   # Division only - no regex literals
  token :PERCENT,       "%"
  token :AMPERSAND,     "&"
  token :PIPE,          "|"
  token :CARET,         "^"
  token :TILDE,         "~"
  token :EXCLAMATION,   "!"
  token :QUESTION,      "?"
  token :COLON,         ":"
  token :ASSIGN,        "="
  token :AT,            "@"   # Decorators (stage 3 proposal)

  # ============================================================================
  # Error handling
  # ============================================================================

  error :INVALID
end

=begin

# =============================================================================
# Demo
# =============================================================================

if __FILE__ == $PROGRAM_NAME
  sample_code = <<~'JAVASCRIPT'
    #!/usr/bin/env node
    // ES2020 Feature Demo

    /* Block comment
       spanning multiple lines */

    import { readFile } from 'fs/promises';
    export default class Counter {
      #count = 0;  // Private field

      constructor(initial = 0) {
        this.#count = initial;
      }

      get value() { return this.#count; }

      increment() {
        this.#count++;
        return this;
      }

      static create(n) {
        return new Counter(n);
      }
    }

    // Numeric literals
    const decimal = 1_000_000;
    const hex = 0xFF_FF;
    const octal = 0o755;
    const binary = 0b1010_1010;
    const bigInt = 9007199254740991n;
    const float = 3.14159e-10;

    // Operators
    const a = 2 ** 10;          // Exponent
    const b = null ?? 'default'; // Nullish coalesce
    const c = obj?.prop?.value;  // Optional chain
    const d = [...array];        // Spread

    // Arrow function
    const add = (x, y) => x + y;

    // Template literal (note: interpolation not tokenized)
    const msg = `Hello, world!`;

    // Async/await
    async function fetchData(url) {
      try {
        const response = await fetch(url);
        return response.json();
      } catch (err) {
        console.error(err);
      } finally {
        console.log('done');
      }
    }

    // Division (not regex!)
    const ratio = width / height / scale;
  JAVASCRIPT

  puts "=== ECMAScript Lexer Demo ==="
  puts
  puts "Input:"
  puts sample_code
  puts
  puts "Tokens:"

  token_count = 0
  ecmascript_lexer.lowlevel_each(sample_code) do |token_id, start, length|
    name = ecmascript_lexer.token_name(token_id)
    text = sample_code.byteslice(start, length)

    # Skip line terminators for cleaner output
    next if name == :LINE_TERMINATOR

    # Truncate long tokens
    display = if text.length > 40
                text[0, 37] + "..."
              else
                text
              end

    # Format comments differently
    if %i[LINE_COMMENT BLOCK_COMMENT HASHBANG].include?(name)
      puts "  #{name.to_s.ljust(24)} #{display.inspect}"
    else
      puts "  #{name.to_s.ljust(24)} #{display.inspect}"
    end

    token_count += 1
  end

  puts
  puts "Total: #{token_count} tokens"
end

=end
