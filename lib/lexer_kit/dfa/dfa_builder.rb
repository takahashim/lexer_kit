# frozen_string_literal: true

module LexerKit
  module DFA
    # DFABuilder converts NFA to DFA using subset construction,
    # then compresses using byte classes.
    class DFABuilder
      def initialize(nfa)
        @nfa = nfa
        @dfa_states = {}
        @dfa_transitions = {}
        @dfa_accept = {}
        @state_count = 1
      end

      # Build DFA from NFA
      # @return [IR::DFATable]
      def build
        initial_set = @nfa.epsilon_closure(Set[@nfa.start_state])
        run_subset_construction(initial_set)
        create_dfa_table
      end

      private

      def run_subset_construction(initial_set)
        get_or_create_state(initial_set)

        worklist = [initial_set]
        processed = Set.new

        while (current_set = worklist.shift)
          next if processed.include?(current_set)

          processed << current_set
          current_state = @dfa_states[current_set]

          (0..255).each do |byte|
            moved = @nfa.move(current_set, byte)
            next if moved.empty?

            target_set = @nfa.epsilon_closure(moved)
            target_state = get_or_create_state(target_set)
            @dfa_transitions[[current_state, byte]] = target_state

            worklist << target_set unless processed.include?(target_set)
          end
        end
      end

      def get_or_create_state(nfa_state_set)
        return @dfa_states[nfa_state_set] if @dfa_states.key?(nfa_state_set)

        state_id = @state_count
        @state_count += 1
        @dfa_states[nfa_state_set] = state_id

        if nfa_state_set.include?(@nfa.accept_state)
          @dfa_accept[state_id] = @nfa.token_id
        end

        state_id
      end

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
          transitions[state * class_count + cls] = target
        end
        transitions
      end

      def create_dfa_table
        byte_class, class_count = build_byte_classes
        transitions = build_transition_table(byte_class, class_count)

        # Minimize DFA using Hopcroft's algorithm
        minimizer = DFAMinimizer.new(
          state_count: @state_count,
          transitions: transitions,
          accept_states: @dfa_accept,
          class_count: class_count
        )
        minimized = minimizer.minimize

        IR::DFATable.new(
          state_count: minimized[:state_count],
          byte_class: byte_class,
          transitions: minimized[:transitions],
          accept_states: minimized[:accept_states]
        )
      end
    end
  end
end
