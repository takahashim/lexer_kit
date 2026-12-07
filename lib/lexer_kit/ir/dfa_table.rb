# frozen_string_literal: true

module LexerKit
  module IR
    # DFATable represents a compiled DFA for pattern matching.
    # Uses byte class compression to reduce table size.
    class DFATable
      # State 0 indicates no valid transition (must match DFA_DEAD_STATE in crates/lexer_kit_core/src/types.rs)
      DEAD_STATE = 0
      # The start state of every DFA (state 0 is the dead state)
      START_STATE = 1
      # Token ID indicating non-accepting state (must match DFA_NO_ACCEPT in crates/lexer_kit_core/src/types.rs)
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

      # Whether the language of the DFA contains the whole of bytes (state 1 is the start).
      # @param bytes [String]
      # @return [Boolean]
      def match?(bytes)
        state = START_STATE
        bytes.each_byte do |byte|
          state = transition(state, byte)
          return false if state == DEAD_STATE
        end
        !accept(state).nil?
      end

      # Whether the language of the DFA contains a nonempty string.
      # @return [Boolean]
      def accepts_nonempty?
        seen = Set.new
        queue = (0..255).map { |byte| transition(START_STATE, byte) }.uniq
        until queue.empty?
          state = queue.shift
          next if state == DEAD_STATE || !seen.add?(state)
          return true if accept(state)

          (0..255).each { |byte| queue << transition(state, byte) }
        end
        false
      end

      # Encode to binary
      # @return [String]
      def to_binary
        parts = []

        # Header: state_count (u16), class_count (u16)
        Limits.check!(@state_count, Limits::U16_MAX, "number of DFA states")
        Limits.check!(@class_count, Limits::U16_MAX, "number of DFA byte classes")
        parts << [@state_count, @class_count].pack("S>S>")

        # Byte class table (256 bytes)
        parts << @byte_class.pack("C256")

        # Transitions (state_count × class_count × u16)
        max_target = @transitions.max
        Limits.check!(max_target, Limits::U16_MAX, "DFA transition target") if max_target
        parts << @transitions.pack("S>*")

        # Accept states count (u16)
        parts << [Limits.check!(@accept_states.size, Limits::U16_MAX, "number of DFA accept states")].pack("S>")

        # Accept states: [state (u16), token_id (u16)] pairs
        @accept_states.each do |state, token_id|
          Limits.check!(state, Limits::U16_MAX, "DFA accept state")
          Limits.check!(token_id, Limits::U16_MAX, "token ID of a DFA accept state")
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
    end
  end
end
