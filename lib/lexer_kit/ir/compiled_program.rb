# frozen_string_literal: true

module LexerKit
  module IR
    # CompiledProgram is the complete compiled lexer ready for execution.
    # It contains instructions, DFA tables, constants, and metadata.
    # Binary serialization is handled by Serializer class.
    #
    # Note: Native methods are included by C extension when loaded.
    class CompiledProgram
      attr_reader :instructions, :dfa_tables, :jump_tables, :constant_pool
      attr_reader :token_names, :mode_names, :keyword_tables, :version, :mode_offsets
      attr_reader :token_meta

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

      # Get all token names
      # @return [Array<Symbol>]
      def tokens
        @token_names.dup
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

      # Low-level lexing with callback (for performance-critical code)
      # @param bytes [String] input bytes
      # @yield [Integer, Integer, Integer] token_id, start, length
      # @raise [RuntimeError] if native extension is not loaded
      def lowlevel_each(bytes, &block)
        bytes = bytes.b

        if LexerKit.use_rust?
          rust_lowlevel_each(bytes, &block)
        else
          raise LexerKit::NativeExtensionError, "C extension not loaded. Call load_native! first." unless LexerKit.native?
          lex_native(bytes, &block)
        end
      end

      # Rust implementation of lowlevel_each
      # @api private
      def rust_lowlevel_each(bytes, &block)
        ensure_rust_native!
        lex_rust_native(bytes, &block)
      end

      # Check if a token ID is an error token
      # Use this for fast error detection in the lex loop
      # @param tok [Integer] token ID
      # @return [Boolean]
      def error_token?(tok)
        @error_token_id ||= token_id(:INVALID)
        tok == @error_token_id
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
        @error_token_id ||= token_id(:INVALID)
        source = Core::Source.new(input, filename: filename)
        Core::Token.new(
          id: tok,
          name: token_name(tok),
          start: start,
          len: len,
          source: source,
          error_token_id: @error_token_id,
          meta: @token_meta[tok]
        )
      end

      # Create a stream-based lexer with lookahead support
      # @param input [String] input string
      # @return [LexStreamNative, RustVM::RustLexStream]
      # @raise [RuntimeError] if native extension is not loaded
      def stream(input)
        if LexerKit.use_rust?
          ensure_rust_native!
          RustVM::RustLexStream.new(self, input)
        else
          raise LexerKit::NativeExtensionError, "C extension not loaded. Call load_native! first." unless LexerKit.native?
          LexStreamNative.new(self, input)
        end
      end

      # Tokenize input and return array of Token objects
      # Source is shared across all tokens for efficient line/col lookup
      # @param input [String] input string
      # @param filename [String, nil] optional filename for diagnostics
      # @return [Array<Core::Token>]
      def tokenize(input, filename: nil)
        bytes = input.b
        source = Core::Source.new(bytes, filename: filename)
        error_token_id = token_id(:INVALID)

        tokens = []
        lowlevel_each(bytes) do |tok_id, start, len|
          tokens << Core::Token.new(
            id: tok_id,
            name: token_name(tok_id),
            start: start,
            len: len,
            source: source,
            error_token_id: error_token_id,
            meta: @token_meta[tok_id]
          )
        end
        tokens
      end

      # Load native representation for fast lexing
      # @return [self]
      def load_native!
        return self unless LexerKit.native?

        load_from_ruby(to_native_data) if respond_to?(:load_from_ruby)
        self
      end

      # Convert to data format for C native loading
      # @return [Hash] data for C extension
      def to_native_data
        {
          instructions: @instructions.map(&:to_binary).join,
          dfa_tables: @dfa_tables.map(&:to_native_format),
          jump_tables: @jump_tables.map(&:to_native_format),
          keyword_tables: @keyword_tables.map(&:to_native_format),
          constant_pool: @constant_pool.entries,
          modes: @mode_offsets.map { |name, offset| [name.to_s, offset] }
        }
      end

      # Encode to binary
      # @return [String]
      def to_binary
        Serializer.to_binary(self)
      end

      # Decode from binary
      # @param bytes [String]
      # @return [CompiledProgram]
      def self.from_binary(bytes)
        Serializer.from_binary(bytes)
      end

      def inspect
        "#<CompiledProgram v#{@version} instructions=#{@instructions.size} tokens=#{@token_names.size} native=#{LexerKit.native?}>"
      end

      private

      # Ensure Rust native is loaded for Rust backend
      # @api private
      def ensure_rust_native!
        return if respond_to?(:rust_native_loaded?) && rust_native_loaded?

        require_relative "../rust_vm"
        raise LexerKit::NativeExtensionError, "Rust extension not available" unless RustVM.available?

        load_rust_native(to_native_data)
      end
    end
  end
end
