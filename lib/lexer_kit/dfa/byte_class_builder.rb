# frozen_string_literal: true

module LexerKit
  module DFA
    # ByteClassBuilder compresses DFA transitions by grouping bytes
    # with identical behavior into equivalence classes.
    class ByteClassBuilder
      # @param dfa_states [Hash] NFA state set → DFA state ID mapping
      # @param dfa_transitions [Hash] [state, byte] → target state mapping
      # @param state_count [Integer] number of DFA states
      def initialize(dfa_states:, dfa_transitions:, state_count:)
        @dfa_states = dfa_states
        @dfa_transitions = dfa_transitions
        @state_count = state_count
      end

      # Build byte classes and transition table
      # @return [Hash] { byte_class:, class_count:, transitions: }
      def build
        byte_class, class_count = build_byte_classes
        transitions = build_transition_table(byte_class, class_count)

        {
          byte_class: byte_class,
          class_count: class_count,
          transitions: transitions
        }
      end

      private

      def build_byte_classes
        signatures = {}

        (0..255).each do |byte|
          sig = @dfa_states.keys.map do |nfa_set|
            state = @dfa_states[nfa_set]
            @dfa_transitions[[state, byte]] || 0
          end
          signatures[byte] = sig
        end

        sig_to_class = {}
        class_count = 0
        byte_class = Array.new(256)

        (0..255).each do |byte|
          sig = signatures[byte]
          unless sig_to_class.key?(sig)
            sig_to_class[sig] = class_count
            class_count += 1
          end
          byte_class[byte] = sig_to_class[sig]
        end

        [byte_class, class_count]
      end

      def build_transition_table(byte_class, class_count)
        transitions = Array.new(@state_count * class_count, 0)
        @dfa_transitions.each do |(state, byte), target|
          cls = byte_class[byte]
          transitions[(state * class_count) + cls] = target
        end
        transitions
      end
    end
  end
end
