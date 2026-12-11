# frozen_string_literal: true

module LexerKit
  module IR
    # CompiledProgram is the complete compiled lexer ready for execution.
    # It contains instructions, DFA tables, constants, and metadata.
    # Binary serialization is handled by Serializer class.
    #
    # Note: Native methods are included by Rust extension when loaded.
    class CompiledProgram
      attr_reader :instructions, :dfa_tables, :jump_tables, :constant_pool, :token_names, :mode_names, :keyword_tables, :version, :mode_offsets, :token_meta

      # @param instructions [Array<Instruction>] instruction list
      # @param dfa_tables [Array<DFATable>] DFA tables
      # @param jump_tables [Array<JumpTable>] jump tables
      # @param constant_pool [ConstantPool] string constants
      # @param modes [Hash<Symbol, Integer>] mode name → start instruction offset
      # @param token_names [Array<Symbol>] token ID → name mapping
      # @param mode_names [Array<Symbol>] mode ID → name mapping
      # @param keyword_tables [Array<KeywordTable>] keyword tables
      # @param token_meta [Hash<Integer, Hash>] token ID → metadata hash
      # @param version [Integer] user-defined version number
      def initialize(
        instructions:,
        dfa_tables: [],
        jump_tables: [],
        constant_pool: nil,
        modes: {},
        token_names: [],
        mode_names: [],
        keyword_tables: [],
        token_meta: {},
        version: 1
      )
        @instructions = instructions.freeze
        @dfa_tables = dfa_tables.freeze
        @jump_tables = jump_tables.freeze
        @constant_pool = constant_pool || ConstantPool.new
        @mode_offsets = modes.freeze
        @token_names = token_names.freeze
        @mode_names = mode_names.freeze
        @keyword_tables = keyword_tables.freeze
        @token_meta = token_meta.freeze
        @version = version
      end

      # Kind of compiled program
      # @return [Symbol]
      def kind
        :program
      end

      # Get token ID by name
      # @param name [Symbol]
      # @return [Integer, nil]
      def token_id(name)
        @token_names.index(name)
      end

      # Get token name by ID
      # @param id [Integer]
      # @return [Symbol, nil]
      def token_name(id)
        @token_names[id]
      end

      # Get all token names (excludes reserved placeholder tokens)
      # @return [Array<Symbol>]
      def tokens
        @token_names.reject { |name| name.to_s.start_with?("__RESERVED_") }
      end

      # Get all mode names
      # @return [Array<Symbol>]
      def modes
        @mode_names.dup
      end

      # Get mode ID by name
      # @param name [Symbol]
      # @return [Integer, nil]
      def mode_id(name)
        @mode_names.index(name)
      end

      # Get mode start offset
      # @param name [Symbol]
      # @return [Integer, nil]
      def mode_offset(name)
        @mode_offsets[name]
      end

      # Low-level lexing with callback (for performance-critical code).
      # The tokens are collected before the block runs, so the block may lex again.
      # @param bytes [String] input bytes
      # @yield [Integer, Integer, Integer] token_id, start, length
      # @return [nil, Enumerator] an Enumerator without a block
      # @raise [TypeError] if bytes is not a String
      # @raise [NativeExtensionError] if Rust extension is not loaded
      def lowlevel_each(bytes, &)
        check_input!(bytes)
        return enum_for(:lowlevel_each, bytes) unless block_given?

        LexerKit.require_native!

        ensure_rust_native!
        each_rust_native(bytes.b, &)
      end

      # The tokens of input as one flat Array of Integers:
      # `[token_id, start, length, token_id, start, length, ...]`, start and length in bytes.
      # The fastest way to read every token: one call, and no object besides the Array.
      # @param input [String] input, read as bytes whatever its encoding
      # @return [Array<Integer>]
      # @raise [TypeError] if input is not a String
      # @raise [NativeExtensionError] if Rust extension is not loaded
      def lowlevel_all(input)
        check_input!(input)
        native_tokens(input)
      end

      # Check if a token ID is an error token
      # Use this for fast error detection in the lex loop
      # @param tok [Integer] token ID
      # @return [Boolean]
      def error_token?(tok)
        tok == LexerKit::INVALID_TOKEN_ID
      end

      # Get metadata for a token ID
      # @param tok [Integer] token ID
      # @return [Hash] metadata hash (empty hash if no metadata)
      def token_meta_for(tok)
        @token_meta[tok] || {}
      end

      # Create a Token object on demand
      # Use this to get rich token info only when needed (e.g., for errors)
      # Source is created internally, so there's zero overhead if not called
      # @param tok [Integer] token ID
      # @param start [Integer] start byte offset
      # @param len [Integer] length in bytes
      # @param input [String] original input string
      # @param filename [String, nil] optional filename for diagnostics
      # @return [Core::Token]
      def make_token(tok, start, len, input:, filename: nil)
        source = Core::Source.new(input, filename: filename)
        Core::Token.new(
          id: tok,
          name: token_name(tok),
          start: start,
          len: len,
          source: source,
          meta: @token_meta[tok]
        )
      end

      # Create a stream-based lexer with lookahead support
      # Returns a Runner that wraps the underlying LexStream.
      # @param input [String] input string
      # @param filename [String, nil] optional filename for diagnostics
      # @param column [Symbol] what a column of Runner#line_col counts: :byte, or :char for
      #   UTF-8 characters (the input must then be UTF-8 or US-ASCII)
      # @return [Runner]
      # @raise [TypeError] if input is not a String
      # @raise [ArgumentError] if column is not :byte or :char, or is :char for another encoding
      # @raise [NativeExtensionError] if Rust extension is not loaded
      def stream(input, filename: nil, column: :byte)
        check_input!(input)
        unless Runner::COLUMN_UNITS.key?(column)
          raise ArgumentError, "column must be :byte or :char, not #{column.inspect}"
        end
        if column == :char && ![Encoding::UTF_8, Encoding::US_ASCII].include?(input.encoding)
          raise ArgumentError, "column: :char needs a UTF-8 or US-ASCII input, not #{input.encoding}"
        end

        LexerKit.require_native!

        ensure_rust_native!
        # The stream keeps its input: a copy, so a later change to the caller's String cannot change its tokens
        lex_stream = create_rust_stream(input.frozen? ? input : input.dup.freeze)
        Runner.new(self, lex_stream, filename: filename, column: column)
      end

      # Tokenize input and return array of Token objects
      # Source is shared across all tokens for efficient line/col lookup
      # @param input [String] input string
      # @param filename [String, nil] optional filename for diagnostics
      # @return [Array<Core::Token>]
      # @raise [TypeError] if input is not a String
      def tokenize(input, filename: nil)
        check_input!(input)
        source = Core::Source.new(input, filename: filename)

        # Straight from the flat Array: a yield per token would cost as much as making the Token.
        flat = native_tokens(source.bytes)
        tokens = []
        i = 0
        n = flat.size
        while i < n
          tok_id = flat[i]
          tokens << Core::Token.new(
            id: tok_id,
            name: token_name(tok_id),
            start: flat[i + 1],
            len: flat[i + 2],
            source: source,
            meta: @token_meta[tok_id]
          )
          i += 3
        end
        tokens
      end

      # Load native representation for fast lexing
      # @return [self]
      def load_native!
        return self unless LexerKit.native?

        ensure_rust_native!
        self
      end

      # Encode to binary
      # @return [String]
      def to_binary
        Serializer.to_binary(self)
      end

      # Decode from binary. The program is loaded into the native extension and frozen.
      # @param bytes [String]
      # @return [CompiledProgram]
      def self.from_binary(bytes)
        Serializer.from_binary(bytes).load_native!.freeze
      end

      # Loads the native program first: a frozen program cannot store it later.
      def freeze
        ensure_rust_native! if LexerKit.native? && !frozen?
        super
      end

      def inspect
        "#<CompiledProgram v#{@version} instructions=#{@instructions.size} tokens=#{@token_names.size} native=#{LexerKit.native?}>"
      end

      private

      # The input must be a String: an object that merely responds to to_str is refused, as the
      # native methods refuse it.
      def check_input!(input)
        return if input.is_a?(String)

        raise TypeError, "wrong argument type #{input.class} (expected String)"
      end

      # The tokens of bytes as one flat Array, [id, start, len, id, start, len, ...]: for
      # tokenize, which makes a Token of each and so needs no yield.
      # @raise [NativeExtensionError] if Rust extension is not loaded
      def native_tokens(bytes)
        LexerKit.require_native!

        ensure_rust_native!
        lex_rust_native(bytes)
      end

      # Ensure Rust native is loaded
      # @api private
      def ensure_rust_native!
        return if respond_to?(:rust_native_loaded?) && rust_native_loaded?

        load_rust_native(to_binary)
      end
    end
  end
end
