# frozen_string_literal: true

require "json"

module LexerKit
  module IR
    # Serializer handles binary encoding/decoding of CompiledProgram.
    # Extracted from CompiledProgram to separate serialization concerns.
    class Serializer
      MAGIC = "LKT1"
      # v3: added token_meta
      # v4: constant lengths are u32 (v3 wrote u16 and truncated longer constants)
      # v5: scan_until runs on SCAN_UNTIL_MATCH and SCAN_UNTIL_UNCLOSED, and keywords belong to
      #     modes. A version 4 program would run with the old meaning, so it is not read.
      FORMAT_VERSION = 5
      # Versions decode reads: only the current one.
      READABLE_FORMAT_VERSIONS = [FORMAT_VERSION].freeze

      # Encode a CompiledProgram to binary format.
      # @param program [CompiledProgram]
      # @return [String] binary data
      def self.to_binary(program)
        new.encode(program)
      end

      # Decode binary data to a CompiledProgram.
      # @param bytes [String] binary data
      # @return [CompiledProgram]
      # @raise [InvalidBinaryError] if the binary is malformed
      def self.from_binary(bytes)
        new.decode(bytes)
      rescue InvalidBinaryError
        raise
      rescue ArgumentError, TypeError, NoMethodError, RangeError, IndexError, EncodingError, JSON::ParserError => e
        # The table decoders read untrusted bytes: whatever a malformed binary breaks becomes one error
        raise InvalidBinaryError, "invalid program binary: #{e.message}"
      end

      # Encode CompiledProgram to binary.
      # @param program [CompiledProgram]
      # @return [String]
      def encode(program)
        parts = []

        # Magic (4 bytes)
        parts << MAGIC

        # Format version (u16)
        parts << [FORMAT_VERSION].pack("S>")

        # User version (u32)
        parts << [Limits.check!(program.version, Limits::U32_MAX, "user version")].pack("L>")

        # Token names
        encode_string_array(parts, program.token_names, "token name")

        # Mode names
        encode_string_array(parts, program.mode_names, "mode name")

        # Modes (name → offset), in mode ID order: PUSH_MODE operands index this list
        modes = program.mode_offsets
        check_mode_order!(program.mode_names, modes.keys)
        parts << [Limits.check!(modes.size, Limits::U16_MAX, "number of modes")].pack("S>")
        modes.each do |name, offset|
          name_bytes = Limits.u16_string!(name, "a mode name")
          parts << [name_bytes.bytesize].pack("S>")
          parts << name_bytes
          parts << [Limits.check!(offset, Limits::U32_MAX, "offset of mode #{name}")].pack("L>")
        end

        # Constant pool
        pool_binary = program.constant_pool.to_binary
        parts << [Limits.check!(pool_binary.bytesize, Limits::U32_MAX, "size of the constant pool")].pack("L>")
        parts << pool_binary

        # DFA tables
        encode_table_array(parts, program.dfa_tables, "DFA table")

        # Jump tables
        encode_table_array(parts, program.jump_tables, "jump table")

        # Keyword tables
        encode_table_array(parts, program.keyword_tables, "keyword table")

        # Token metadata
        encode_token_meta(parts, program.token_meta)

        # Instructions
        instructions = program.instructions
        parts << [Limits.check!(instructions.size, Limits::U32_MAX, "number of instructions")].pack("L>")
        instructions.each do |instr|
          parts << instr.to_binary
        end

        parts.join
      end

      # Decode binary data to CompiledProgram.
      # @param bytes [String]
      # @return [CompiledProgram]
      def decode(bytes)
        @bytes = bytes
        @pos = 0

        # Magic
        magic = read_bytes(4)
        raise ArgumentError, "invalid magic: #{magic.inspect}" unless magic == MAGIC

        # Format version
        format_version = read_uint16
        unless READABLE_FORMAT_VERSIONS.include?(format_version)
          raise ArgumentError, "unsupported format version: #{format_version}"
        end

        # User version
        version = read_uint32

        # Token names
        token_names = decode_symbol_array

        # Mode names
        mode_names = decode_symbol_array

        # Modes
        mode_count = read_uint16
        modes = {}
        mode_count.times do
          name = read_symbol
          offset = read_uint32
          modes[name] = offset
        end

        check_mode_order!(mode_names, modes.keys)

        # Constant pool
        pool_len = read_uint32
        pool_bytes = read_bytes(pool_len)
        constant_pool, consumed = ConstantPool.from_binary(pool_bytes)
        raise ArgumentError, "trailing bytes after the constant pool" unless consumed == pool_bytes.bytesize

        # DFA tables
        dfa_tables = decode_table_array(DFATable)

        # Jump tables
        jump_tables = decode_table_array(JumpTable)

        # Keyword tables
        keyword_tables = decode_table_array(KeywordTable)

        # Token metadata
        token_meta = decode_token_meta

        # Instructions
        instr_count = read_uint32
        instructions = []
        instr_count.times do
          instructions << Instruction.from_binary(read_bytes(4))
        end
        raise ArgumentError, "trailing bytes after the program" unless @pos == @bytes.bytesize

        CompiledProgram.new(
          instructions: instructions,
          dfa_tables: dfa_tables,
          jump_tables: jump_tables,
          constant_pool: constant_pool,
          modes: modes,
          token_names: token_names,
          mode_names: mode_names,
          keyword_tables: keyword_tables,
          token_meta: token_meta,
          version: version
        )
      end

      private

      # The mode list (name → offset) must be in mode ID order, the order of mode_names:
      # PUSH_MODE operands are mode IDs, and the VM finds a mode's offset by its position in
      # the mode list. A program whose two lists disagree would enter the wrong mode, so it is
      # rejected rather than reordered.
      def check_mode_order!(mode_names, mode_list_names)
        return if mode_names.map(&:to_sym) == mode_list_names.map(&:to_sym)

        raise ArgumentError,
              "mode list #{mode_list_names.inspect} is not in mode ID order #{mode_names.inspect}"
      end

      # Encode an array of symbol names as length-prefixed strings.
      def encode_string_array(parts, names, what)
        parts << [Limits.check!(names.size, Limits::U16_MAX, "number of #{what}s")].pack("S>")
        names.each do |name|
          name_bytes = Limits.u16_string!(name, "a #{what}")
          parts << [name_bytes.bytesize].pack("S>")
          parts << name_bytes
        end
      end

      # Encode an array of tables (DFA, Jump, Keyword).
      def encode_table_array(parts, tables, what)
        parts << [Limits.check!(tables.size, Limits::U16_MAX, "number of #{what}s")].pack("S>")
        tables.each do |table|
          table_binary = table.to_binary
          parts << [Limits.check!(table_binary.bytesize, Limits::U32_MAX, "size of a #{what}")].pack("L>")
          parts << table_binary
        end
      end

      # Decode a name, written as its UTF-8 bytes.
      def read_symbol
        name = read_length_prefixed_string.force_encoding(Encoding::UTF_8)
        raise ArgumentError, "name is not valid UTF-8: #{name.b.inspect}" unless name.valid_encoding?

        name.to_sym
      end

      # Decode an array of symbols.
      def decode_symbol_array
        count = read_uint16
        symbols = []
        count.times do
          symbols << read_symbol
        end
        symbols
      end

      # Decode an array of tables.
      def decode_table_array(table_class)
        count = read_uint16
        tables = []
        count.times do
          table_len = read_uint32
          table, = table_class.from_binary(read_bytes(table_len))
          tables << table
        end
        tables
      end

      # Read raw bytes.
      def read_bytes(len)
        data = @bytes.byteslice(@pos, len)
        raise ArgumentError, "program binary is truncated at byte #{@pos}" if data.nil? || data.bytesize != len

        @pos += len
        data
      end

      # Read unsigned 16-bit big-endian.
      def read_uint16
        read_bytes(2).unpack1("S>")
      end

      # Read unsigned 32-bit big-endian.
      def read_uint32
        read_bytes(4).unpack1("L>")
      end

      # Read length-prefixed string (u16 length + bytes).
      def read_length_prefixed_string
        len = read_uint16
        read_bytes(len)
      end

      # Encode token metadata hash.
      # Format: [count: u16] [token_id: u16, json_len: u16, json: bytes]×n
      def encode_token_meta(parts, token_meta)
        parts << [Limits.check!(token_meta.size, Limits::U16_MAX, "number of token metadata entries")].pack("S>")
        token_meta.each do |token_id, meta|
          json_bytes = Limits.u16_string!(JSON.generate(meta), "token metadata")
          parts << [Limits.check!(token_id, Limits::U16_MAX, "token ID of token metadata"), json_bytes.bytesize].pack("S>S>")
          parts << json_bytes
        end
      end

      # Decode token metadata hash.
      def decode_token_meta
        count = read_uint16
        token_meta = {}
        count.times do
          token_id = read_uint16
          json_len = read_uint16
          json_bytes = read_bytes(json_len)
          meta = JSON.parse(json_bytes, symbolize_names: true)
          token_meta[token_id] = meta
        end
        token_meta
      end
    end
  end
end
