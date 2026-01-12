# frozen_string_literal: true

module LexerKit
  module IR
    # Serializer handles binary encoding/decoding of CompiledProgram.
    # Extracted from CompiledProgram to separate serialization concerns.
    class Serializer
      MAGIC = "LKT1"
      FORMAT_VERSION = 3 # v3: added token_meta

      # Encode a CompiledProgram to binary format.
      # @param program [CompiledProgram]
      # @return [String] binary data
      def self.to_binary(program)
        new.encode(program)
      end

      # Decode binary data to a CompiledProgram.
      # @param bytes [String] binary data
      # @return [CompiledProgram]
      def self.from_binary(bytes)
        new.decode(bytes)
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
        parts << [program.version].pack("L>")

        # Token names
        encode_string_array(parts, program.token_names)

        # Mode names
        encode_string_array(parts, program.mode_names)

        # Modes (name → offset mapping)
        modes = program.mode_offsets
        parts << [modes.size].pack("S>")
        modes.each do |name, offset|
          name_bytes = name.to_s.b
          parts << [name_bytes.bytesize].pack("S>")
          parts << name_bytes
          parts << [offset].pack("L>")
        end

        # Constant pool
        pool_binary = program.constant_pool.to_binary
        parts << [pool_binary.bytesize].pack("L>")
        parts << pool_binary

        # DFA tables
        encode_table_array(parts, program.dfa_tables)

        # Jump tables
        encode_table_array(parts, program.jump_tables)

        # Keyword tables
        encode_table_array(parts, program.keyword_tables)

        # Token metadata
        encode_token_meta(parts, program.token_meta)

        # Instructions
        instructions = program.instructions
        parts << [instructions.size].pack("L>")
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
        raise ArgumentError, "unsupported format version: #{format_version}" unless format_version == FORMAT_VERSION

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
          name = read_length_prefixed_string.to_sym
          offset = read_uint32
          modes[name] = offset
        end

        # Constant pool
        pool_len = read_uint32
        constant_pool, = ConstantPool.from_binary(read_bytes(pool_len))

        # DFA tables
        dfa_tables = decode_table_array(DFATable)

        # Jump tables
        jump_tables = decode_table_array(JumpTable)

        # Keyword tables
        keyword_tables = decode_table_array(KeywordTable)

        # Token metadata
        token_meta = format_version >= 3 ? decode_token_meta : {}

        # Instructions
        instr_count = read_uint32
        instructions = []
        instr_count.times do
          instructions << Instruction.from_binary(read_bytes(4))
        end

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

      # Encode an array of symbol names as length-prefixed strings.
      def encode_string_array(parts, names)
        parts << [names.size].pack("S>")
        names.each do |name|
          name_bytes = name.to_s.b
          parts << [name_bytes.bytesize].pack("S>")
          parts << name_bytes
        end
      end

      # Encode an array of tables (DFA, Jump, Keyword).
      def encode_table_array(parts, tables)
        parts << [tables.size].pack("S>")
        tables.each do |table|
          table_binary = table.to_binary
          parts << [table_binary.bytesize].pack("L>")
          parts << table_binary
        end
      end

      # Decode an array of symbols.
      def decode_symbol_array
        count = read_uint16
        symbols = []
        count.times do
          symbols << read_length_prefixed_string.to_sym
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
        require "json"
        parts << [token_meta.size].pack("S>")
        token_meta.each do |token_id, meta|
          json = JSON.generate(meta)
          json_bytes = json.b
          parts << [token_id, json_bytes.bytesize].pack("S>S>")
          parts << json_bytes
        end
      end

      # Decode token metadata hash.
      def decode_token_meta
        require "json"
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
