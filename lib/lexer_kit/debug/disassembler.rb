# frozen_string_literal: true

require "stringio"

module LexerKit
  module Debug
    # Disassembler for CompiledProgram instructions
    class Disassembler
      def initialize(program)
        @program = program
      end

      # Disassemble all instructions
      # @param io [IO] output stream (default: StringIO)
      # @return [String] disassembled output
      def disassemble(io: nil)
        output = io || StringIO.new

        # Header
        output.puts "# LexerKit Disassembly"
        output.puts "# Version: #{@program.version}"
        output.puts "# Instructions: #{@program.instructions.size}"
        output.puts "# Tokens: #{@program.token_names.join(', ')}"
        output.puts "# Modes: #{@program.mode_names.join(', ')}"
        output.puts

        # Mode labels
        mode_labels = {}
        @program.mode_offsets.each do |name, offset|
          mode_labels[offset] = name
        end

        # Disassemble each instruction
        @program.instructions.each_with_index do |instr, offset|
          # Mode label
          if mode_labels[offset]
            output.puts
            output.puts "#{mode_labels[offset]}:"
          end

          line = format_instruction(offset, instr)
          output.puts line
        end

        io ? nil : output.string
      end

      private

      def format_instruction(offset, instr)
        addr = format("%04d", offset)
        name = IR::Opcode.name(instr.opcode).ljust(16)
        arg_str = format_arg(instr)

        "  #{addr}: #{name}#{arg_str}"
      end

      def format_arg(instr)
        # rubocop:disable Lint/DuplicateBranch
        case instr.opcode
        when IR::Opcode::DFA_RUN
          "dfa=#{instr.arg}"
        when IR::Opcode::DFA_RUN_IF_MATCH
          dfa_id = (instr.arg >> 14) & 0x3FF
          fail_target = instr.arg & 0x3FFF
          "dfa=#{dfa_id} fail->#{format('%04d', fail_target)}"
        when IR::Opcode::SCAN_UNTIL
          literal = @program.constant_pool.get(instr.arg)
          "const=#{instr.arg} #{literal.inspect}"
        when IR::Opcode::SCAN_INDENTED_DELIM
          config = @program.constant_pool.get(instr.arg)
          "const=#{instr.arg} bytes=#{config.bytesize}"
        when IR::Opcode::MATCH_LITERAL
          literal = @program.constant_pool.get(instr.arg)
          "const=#{instr.arg} #{literal.inspect}"
        when IR::Opcode::MATCH_LITERAL_OR_JUMP
          const_id = (instr.arg >> 14) & 0x3FF
          fail_target = instr.arg & 0x3FFF
          literal = @program.constant_pool.get(const_id)
          "const=#{const_id} #{literal.inspect} fail->#{format('%04d', fail_target)}"
        when IR::Opcode::MATCH_RANGE
          min_byte = (instr.arg >> 8) & 0xFF
          max_byte = instr.arg & 0xFF
          "[#{format_byte(min_byte)}-#{format_byte(max_byte)}]"
        when IR::Opcode::SWITCH_BYTE
          "table=#{instr.arg}"
        when IR::Opcode::JUMP
          "-> #{format('%04d', instr.arg)}"
        when IR::Opcode::JUMP_IF_FAIL
          "-> #{format('%04d', instr.arg)}"
        when IR::Opcode::JUMP_IF_EOF
          "-> #{format('%04d', instr.arg)}"
        when IR::Opcode::PUSH_MODE
          mode_name = @program.mode_names[instr.arg] || instr.arg
          "mode=#{mode_name}"
        when IR::Opcode::POP_MODE
          ""
        when IR::Opcode::EMIT
          token_name = @program.token_name(instr.arg) || instr.arg
          "token=#{token_name}"
        when IR::Opcode::EMIT_SKIP
          ""
        when IR::Opcode::EMIT_ERROR
          token_name = @program.token_name(instr.arg) || instr.arg
          "token=#{token_name}"
        when IR::Opcode::EMIT_AND_JUMP
          token_id = (instr.arg >> 14) & 0x3FF
          jump_target = instr.arg & 0x3FFF
          token_name = @program.token_name(token_id) || token_id
          "token=#{token_name} -> #{format('%04d', jump_target)}"
        when IR::Opcode::MARK
          ""
        when IR::Opcode::KEYWORD_LOOKUP
          "table=#{instr.arg}"
        when IR::Opcode::LITERAL_TRIE_RUN
          "const=#{instr.arg}"
        when IR::Opcode::SET_MATCH_ORDER
          "order=#{instr.arg}"
        when IR::Opcode::SET_MATCH_IP
          "-> #{format('%04d', instr.arg)}"
        when IR::Opcode::CLEAR_BEST
          ""
        when IR::Opcode::UPDATE_BEST
          ""
        when IR::Opcode::RESET_POS
          ""
        when IR::Opcode::COMMIT_BEST
          "-> #{format('%04d', instr.arg)}"
        when IR::Opcode::SET_MATCH
          order = (instr.arg >> 14) & 0x3FF
          action_ip = instr.arg & 0x3FFF
          "order=#{order} -> #{format('%04d', action_ip)}"
        when IR::Opcode::LITERAL_TRIE_COMMIT
          const_id = (instr.arg >> 14) & 0x3FF
          fail_target = instr.arg & 0x3FFF
          "const=#{const_id} fail->#{format('%04d', fail_target)}"
        when IR::Opcode::EMIT_SKIP_AND_JUMP
          "-> #{format('%04d', instr.arg)}"
        when IR::Opcode::HALT
          ""
        else
          instr.arg.to_s
        end
        # rubocop:enable Lint/DuplicateBranch
      end

      def format_byte(byte)
        if byte >= 0x20 && byte < 0x7F
          "'#{byte.chr}'"
        else
          format("0x%02X", byte)
        end
      end
    end
  end
end
