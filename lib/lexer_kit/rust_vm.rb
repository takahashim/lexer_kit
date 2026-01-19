# frozen_string_literal: true

module LexerKit
  # RustVM provides an alternative VM implementation using the Rust extension.
  # This is used for benchmarking against the C implementation.
  module RustVM
    class << self
      # Check if the Rust extension is available
      # @return [Boolean]
      def available?
        @available ||= begin
          require "lexer_kit_rust/lexer_kit_rust"
          true
        rescue LoadError
          false
        end
      end

      # Load Rust extension
      # @return [Boolean] true if loaded successfully
      def load!
        return true if @loaded

        if available?
          @loaded = true
          true
        else
          false
        end
      end

      # Check if loaded
      # @return [Boolean]
      def loaded?
        @loaded == true
      end
    end

    # RustCompiledProgram wraps a CompiledProgram and uses the Rust VM for execution
    class CompiledProgram
      attr_reader :original

      # Create a Rust VM wrapper around an existing CompiledProgram
      # @param compiled_program [LexerKit::IR::CompiledProgram]
      def initialize(compiled_program)
        @original = compiled_program
        @rust_handle = nil
        load_rust!
      end

      # Delegate token/mode methods to original
      def token_id(name) = @original.token_id(name)
      def token_name(id) = @original.token_name(id)
      def tokens = @original.tokens
      def modes = @original.modes
      def mode_id(name) = @original.mode_id(name)
      def mode_offset(name) = @original.mode_offset(name)
      def error_token?(tok) = @original.error_token?(tok)
      def token_meta_for(tok) = @original.token_meta_for(tok)
      def make_token(tok, start, len, input:, filename: nil)
        @original.make_token(tok, start, len, input: input, filename: filename)
      end

      # Low-level lexing with callback (Rust implementation)
      # @param bytes [String] input bytes
      # @yield [Integer, Integer, Integer] token_id, start, length
      def lowlevel_each(bytes, &block)
        raise "Rust extension not loaded" unless RustVM.loaded?
        raise "Rust handle not initialized" unless @rust_handle

        bytes = bytes.b
        @rust_handle.lex_native_block(bytes, &block)
      end

      # Tokenize input and return array of tokens (as tuples)
      # @param bytes [String] input bytes
      # @return [Array<Array(Integer, Integer, Integer)>] array of [token_id, start, length]
      def lex_all(bytes)
        raise "Rust extension not loaded" unless RustVM.loaded?
        raise "Rust handle not initialized" unless @rust_handle

        bytes = bytes.b
        @rust_handle.lex_native(bytes)
      end

      # Tokenize input and return array of Token objects
      # @param input [String] input string
      # @param filename [String, nil] optional filename for diagnostics
      # @return [Array<Core::Token>]
      def tokenize(input, filename: nil)
        bytes = input.b
        source = Core::Source.new(bytes, filename: filename)
        error_token_id = token_id(:INVALID)

        lex_all(bytes).map do |tok_id, start, len|
          Core::Token.new(
            id: tok_id,
            name: token_name(tok_id),
            start: start,
            len: len,
            source: source,
            error_token_id: error_token_id,
            meta: @original.token_meta_for(tok_id)
          )
        end
      end

      # Create a stream-based lexer
      # @param input [String] input string
      # @return [RustLexStream]
      def stream(input)
        RustLexStream.new(self, input)
      end

      # Create a FastLexStream (used internally by RustLexStream)
      # @api private
      def create_rust_stream(input)
        raise "Rust handle not initialized" unless @rust_handle

        @rust_handle.create_fast_stream(input)
      end

      # Check if Rust native is loaded (compatibility with RustNative module)
      # @api private
      def rust_native_loaded?
        !@rust_handle.nil?
      end

      def inspect
        "#<RustVM::CompiledProgram tokens=#{tokens.size} rust_loaded=#{RustVM.loaded?}>"
      end

      private

      # Ensure Rust native is loaded (compatibility with RustNative module)
      # @api private
      def ensure_rust_native!
        load_rust! unless @rust_handle
      end

      def load_rust!
        return unless RustVM.load!

        native_data = @original.to_native_data
        @rust_handle = LexerKit::IR::RustHandle.load_from_ruby(native_data)
      end
    end

    # High-performance stream wrapper using FastLexStream (Rust)
    # API-compatible with LexStreamNative
    class RustLexStream
      def initialize(program, input)
        @program = program
        @original_input = input  # Keep original for text extraction (preserves encoding)
        @input = input.b         # Binary for Rust FFI
        @stream = nil
      end

      # Advance to next token
      # @return [self]
      def advance
        ensure_stream!
        @stream.advance
        self
      end

      # Check if at EOF
      # @return [Boolean]
      def eof?
        ensure_stream!
        @stream.eof?
      end

      # Get current token ID
      # @return [Integer, nil]
      def token_id
        ensure_stream!
        id = @stream.token_id
        id && id >= 0 ? id : nil
      end

      # Get token name
      # @param id [Integer, nil] token ID (defaults to current token)
      # @return [Symbol, nil]
      def token_name(id = nil)
        id ||= token_id
        id && @program.token_name(id)
      end

      # Get current token start position
      # @return [Integer, nil]
      def start
        ensure_stream!
        return nil if eof?

        @stream.start
      end

      # Get current token length
      # @return [Integer, nil]
      def len
        ensure_stream!
        return nil if eof?

        @stream.len
      end

      # Get current token text (alias: value)
      # Uses rb_str_subseq to preserve encoding coderange from original string
      # @return [String, nil]
      def text
        ensure_stream!
        return nil if eof?

        @stream.text_from(@original_input)
      end
      alias value text

      # Check if token is an error
      # @param id [Integer, nil] token ID to check (defaults to current token)
      # @return [Boolean]
      def error?(id = nil)
        id ||= token_id
        id ? @program.error_token?(id) : false
      end

      # Get line and column for current token
      # @return [Array(Integer, Integer), nil] [line, column] (1-based)
      def line_col
        s = start
        return nil unless s

        line = @input[0, s].count("\n") + 1
        last_newline = @input.rindex("\n", [s - 1, 0].max)
        col = last_newline ? s - last_newline : s + 1
        [line, col]
      end

      # Create a Token object for current position
      # @param filename [String, nil] optional filename
      # @return [Core::Token, nil]
      def make_token(filename: nil)
        tok_id = token_id
        s = start
        l = len
        return nil unless tok_id && s && l

        # Use @original_input to preserve encoding (not @input which is BINARY)
        @program.make_token(tok_id, s, l, input: @original_input, filename: filename)
      end

      # Lookahead token ID
      # @param n [Integer] number of tokens ahead (1 = next token)
      # @return [Integer, nil]
      def peek_token_id(n = 1)
        raise ArgumentError, "offset must be non-negative" if n.negative?

        ensure_stream!
        id = @stream.peek_token_id(n)
        id && id >= 0 ? id : nil
      end

      # Lookahead token name
      # @param n [Integer] number of tokens ahead (1 = next token)
      # @return [Symbol, nil]
      def peek_token_name(n = 1)
        id = peek_token_id(n)
        id && @program.token_name(id)
      end

      # Lookahead start position
      # @param n [Integer] number of tokens ahead (1 = next token)
      # @return [Integer, nil]
      def peek_start(n = 1)
        raise ArgumentError, "offset must be non-negative" if n.negative?

        ensure_stream!
        @stream.peek_start(n)
      end

      # Lookahead length
      # @param n [Integer] number of tokens ahead (1 = next token)
      # @return [Integer, nil]
      def peek_len(n = 1)
        raise ArgumentError, "offset must be non-negative" if n.negative?

        ensure_stream!
        @stream.peek_len(n)
      end

      # Lookahead text
      # Uses rb_str_subseq to preserve encoding coderange from original string
      # @param n [Integer] number of tokens ahead (1 = next token)
      # @return [String, nil]
      def peek_text(n = 1)
        raise ArgumentError, "offset must be non-negative" if n.negative?

        ensure_stream!
        @stream.peek_text_from(@original_input, n)
      end

      private

      def ensure_stream!
        return if @stream

        # Use RustNative module's create_rust_stream method
        @program.send(:ensure_rust_native!)
        @stream = @program.create_rust_stream(@input)
      end
    end
  end
end
