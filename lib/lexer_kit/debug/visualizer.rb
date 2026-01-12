# frozen_string_literal: true

require "stringio"

module LexerKit
  module Debug
    # Visualizer for DFA tables and Jump tables
    module Visualizer
      # Format a DFA table as a readable string
      # @param dfa [IR::DFATable] the DFA table
      # @param program [IR::CompiledProgram, nil] optional program for token names
      # @return [String]
      def self.format_dfa(dfa, program: nil)
        output = StringIO.new

        output.puts "DFA Table"
        output.puts "  States: #{dfa.state_count}"
        output.puts "  Classes: #{dfa.class_count}"
        output.puts

        # Byte class mapping (show non-zero classes)
        output.puts "  Byte Classes:"
        classes_by_value = Hash.new { |h, k| h[k] = [] }
        dfa.byte_class.each_with_index do |cls, byte|
          classes_by_value[cls] << byte if cls > 0
        end
        classes_by_value.sort.each do |cls, bytes|
          byte_ranges = compress_ranges(bytes)
          output.puts "    Class #{cls}: #{byte_ranges}"
        end
        output.puts

        # Transitions (non-dead state transitions)
        output.puts "  Transitions:"
        (1...dfa.state_count).each do |state|
          transitions = []
          (0...dfa.class_count).each do |cls|
            # Access transitions array directly: transitions[state * class_count + cls]
            next_state = dfa.transitions[state * dfa.class_count + cls]
            if next_state && next_state != 0 # Not dead state
              transitions << "c#{cls}->s#{next_state}"
            end
          end
          if transitions.any?
            accept = dfa.accept(state)
            accept_str = accept ? " [accept: #{format_token(accept, program)}]" : ""
            output.puts "    State #{state}: #{transitions.join(', ')}#{accept_str}"
          end
        end
        output.puts

        # Accept states
        output.puts "  Accept States:"
        (1...dfa.state_count).each do |state|
          token = dfa.accept(state)
          if token
            output.puts "    State #{state}: #{format_token(token, program)}"
          end
        end

        output.string
      end

      # Format a DFA table as Graphviz DOT format
      # @param dfa [IR::DFATable] the DFA table
      # @param program [IR::CompiledProgram, nil] optional program for token names
      # @return [String]
      def self.dfa_to_dot(dfa, program: nil)
        output = StringIO.new

        output.puts "digraph DFA {"
        output.puts "  rankdir=LR;"
        output.puts "  node [shape=circle];"
        output.puts

        # Mark accept states with double circle
        (1...dfa.state_count).each do |state|
          token = dfa.accept(state)
          if token
            label = format_token(token, program)
            output.puts "  s#{state} [shape=doublecircle, label=\"#{state}\\n#{label}\"];"
          end
        end
        output.puts

        # Build class to byte mapping for edge labels
        bytes_by_class = Hash.new { |h, k| h[k] = [] }
        dfa.byte_class.each_with_index do |cls, byte|
          bytes_by_class[cls] << byte
        end

        # Transitions
        (1...dfa.state_count).each do |state|
          (0...dfa.class_count).each do |cls|
            next_state = dfa.transitions[state * dfa.class_count + cls]
            next if next_state.nil? || next_state == 0 # Skip dead state

            bytes = bytes_by_class[cls]
            label = compress_ranges(bytes)
            output.puts "  s#{state} -> s#{next_state} [label=\"#{escape_dot(label)}\"];"
          end
        end

        output.puts "}"
        output.string
      end

      # Format a JumpTable as a readable string
      # @param table [IR::JumpTable] the jump table
      # @return [String]
      def self.format_jump_table(table)
        output = StringIO.new

        output.puts "Jump Table"
        output.puts "  Default: -> #{format('%04d', table.default_offset)}"
        output.puts "  Entries:"

        # Group entries by target offset
        by_offset = Hash.new { |h, k| h[k] = [] }
        table.entries.each do |byte, offset|
          by_offset[offset] << byte
        end

        by_offset.sort.each do |offset, bytes|
          byte_str = compress_ranges(bytes)
          output.puts "    #{byte_str} -> #{format('%04d', offset)}"
        end

        output.string
      end

      # Format a KeywordTable as a readable string
      # @param table [IR::KeywordTable] the keyword table
      # @param program [IR::CompiledProgram, nil] optional program for token names
      # @return [String]
      def self.format_keyword_table(table, program: nil)
        output = StringIO.new

        output.puts "Keyword Table"
        output.puts "  Base Token: #{format_token(table.base_token_id, program)}"
        output.puts "  Keywords:"

        table.keywords.each do |keyword, token_id|
          output.puts "    #{keyword.inspect} -> #{format_token(token_id, program)}"
        end

        output.string
      end

      private_class_method def self.format_token(token_id, program)
        if program
          name = program.token_name(token_id)
          name ? "#{name} (#{token_id})" : token_id.to_s
        else
          token_id.to_s
        end
      end

      private_class_method def self.compress_ranges(bytes)
        return "" if bytes.empty?

        bytes = bytes.sort.uniq
        ranges = []
        start = bytes.first
        last = start

        bytes[1..].each do |byte|
          if byte == last + 1
            last = byte
          else
            ranges << format_range(start, last)
            start = byte
            last = byte
          end
        end
        ranges << format_range(start, last)

        ranges.join(", ")
      end

      private_class_method def self.format_range(start, last)
        if start == last
          format_byte(start)
        else
          "#{format_byte(start)}-#{format_byte(last)}"
        end
      end

      private_class_method def self.format_byte(byte)
        case byte
        when 0x22 then "'\"'"
        when 0x5C then "'\\'"
        when 0x20...0x7F then "'#{byte.chr}'"
        else format("0x%02X", byte)
        end
      end

      private_class_method def self.escape_dot(str)
        str.gsub("\\", "\\\\\\\\").gsub("\"", "\\\"")
      end
    end
  end
end
