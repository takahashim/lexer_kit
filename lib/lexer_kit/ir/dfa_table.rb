# frozen_string_literal: true

module LexerKit
  module IR
    # DFATable represents a compiled DFA for pattern matching.
    # Uses byte class compression to reduce table size.
    class DFATable
      # State 0 indicates no valid transition (must match C DFA_DEAD_STATE)
      DEAD_STATE = 0
      # Token ID indicating non-accepting state (must match C DFA_NO_ACCEPT)
      NO_ACCEPT = 0xFFFF

      attr_reader :state_count, :class_count, :byte_class, :transitions, :accept_states

      # @param state_count [Integer] number of states
      # @param byte_class [Array<Integer>] 256-element array mapping bytes to classes
      # @param transitions [Array<Integer>] state × class → next_state
      # @param accept_states [Hash<Integer, Integer>] state → token_id for accepting states
      def initialize(state_count:, byte_class:, transitions:, accept_states:)
        @state_count = state_count
        @byte_class = byte_class.freeze
        @class_count = byte_class.max + 1
        @transitions = transitions.freeze
        @accept_states = accept_states.freeze
      end

      # Get next state for current state and input byte
      # @param state [Integer] current state
      # @param byte [Integer] input byte
      # @return [Integer] next state (0 = dead state)
      def transition(state, byte)
        cls = @byte_class[byte]
        @transitions[(state * @class_count) + cls]
      end

      # Check if state is accepting
      # @param state [Integer]
      # @return [Integer, nil] token ID if accepting, nil otherwise
      def accept(state)
        @accept_states[state]
      end

      # Encode to binary
      # @return [String]
      def to_binary
        parts = []

        # Header: state_count (u16), class_count (u16)
        parts << [@state_count, @class_count].pack("S>S>")

        # Byte class table (256 bytes)
        parts << @byte_class.pack("C256")

        # Transitions (state_count × class_count × u16)
        parts << @transitions.pack("S>*")

        # Accept states count (u16)
        parts << [@accept_states.size].pack("S>")

        # Accept states: [state (u16), token_id (u16)] pairs
        @accept_states.each do |state, token_id|
          parts << [state, token_id].pack("S>S>")
        end

        parts.join
      end

      # Decode from binary
      # @param bytes [String]
      # @return [Array(DFATable, Integer)] [table, bytes_consumed]
      def self.from_binary(bytes)
        pos = 0

        state_count, class_count = bytes.byteslice(pos, 4).unpack("S>S>")
        pos += 4

        byte_class = bytes.byteslice(pos, 256).unpack("C256")
        pos += 256

        trans_size = state_count * class_count
        transitions = bytes.byteslice(pos, trans_size * 2).unpack("S>*")
        pos += trans_size * 2

        accept_count = bytes.byteslice(pos, 2).unpack1("S>")
        pos += 2

        accept_states = {}
        accept_count.times do
          state, token_id = bytes.byteslice(pos, 4).unpack("S>S>")
          accept_states[state] = token_id
          pos += 4
        end

        table = new(
          state_count: state_count,
          byte_class: byte_class,
          transitions: transitions,
          accept_states: accept_states
        )

        [table, pos]
      end

      def inspect
        "#<DFATable states=#{@state_count} classes=#{@class_count} accepts=#{@accept_states.size}>"
      end

      # Convert to format suitable for C native loading
      # Returns dense accept_tokens array for O(1) lookup
      # @return [Hash] data for C extension
      def to_native_format
        # Build dense array: accept_tokens[state] = token_id
        accept_tokens = Array.new(@state_count, NO_ACCEPT)
        @accept_states.each { |state, token_id| accept_tokens[state] = token_id }
        {
          state_count: @state_count,
          class_count: @class_count,
          byte_class: @byte_class.pack("C*"),
          transitions: @transitions.pack("S>*"),
          accept_tokens: accept_tokens.pack("S>*")
        }
      end
    end
  end
end
