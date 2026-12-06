# frozen_string_literal: true

module LexerKit
  module DFA
    # DFAMinimizer reduces DFA state count by partition refinement (Moore's algorithm).
    # Merges equivalent states while preserving language recognition.
    class DFAMinimizer
      # @param state_count [Integer] number of states (including dead state 0)
      # @param transitions [Array<Integer>] state × class_count → next_state
      # @param accept_states [Hash<Integer, Integer>] state → token_id
      # @param class_count [Integer] number of byte classes
      def initialize(state_count:, transitions:, accept_states:, class_count:)
        @state_count = state_count
        @transitions = transitions
        @accept_states = accept_states
        @class_count = class_count
      end

      # Minimize the DFA
      # @return [Hash] { state_count:, transitions:, accept_states: }
      def minimize
        return trivial_result if @state_count <= 2

        # 1. Initial partition: group by acceptance status and token_id
        partitions = build_initial_partitions

        # 2. Split partitions until no state's transitions tell its partition apart
        partitions = refine_partitions(partitions)

        # 3. Build minimized DFA
        build_minimized_dfa(partitions)
      end

      private

      def trivial_result
        {
          state_count: @state_count,
          transitions: @transitions,
          accept_states: @accept_states
        }
      end

      def build_initial_partitions
        # Non-accepting states (excluding dead state 0)
        non_accept = (1...@state_count).reject { |s| @accept_states.key?(s) }

        # Accepting states grouped by token_id
        accept_groups = @accept_states.group_by { |_, tid| tid }
                                      .transform_values { |pairs| pairs.map(&:first) }

        partitions = []
        partitions << non_accept unless non_accept.empty?
        accept_groups.each_value { |states| partitions << states }

        partitions
      end

      def refine_partitions(partitions)
        # Build state → partition index mapping
        state_to_partition = build_state_mapping(partitions)

        loop do
          new_partitions = []
          changed = false

          partitions.each do |partition|
            split = split_partition(partition, state_to_partition)
            new_partitions.concat(split)
            changed = true if split.size > 1
          end

          break unless changed

          partitions = new_partitions
          state_to_partition = build_state_mapping(partitions)
        end

        partitions
      end

      def build_state_mapping(partitions)
        mapping = {}
        partitions.each_with_index do |states, idx|
          states.each { |s| mapping[s] = idx }
        end
        mapping
      end

      def split_partition(partition, state_to_partition)
        return [partition] if partition.size <= 1

        # Group states by their transition signature
        groups = partition.group_by do |state|
          compute_signature(state, state_to_partition)
        end

        groups.values
      end

      def compute_signature(state, state_to_partition)
        (0...@class_count).map do |cls|
          target = @transitions[(state * @class_count) + cls]
          if target.zero?
            -1 # Dead state
          else
            state_to_partition[target] || -1
          end
        end
      end

      def build_minimized_dfa(partitions)
        # Find which partition contains the start state (state 1)
        state_to_partition = build_state_mapping(partitions)
        start_partition = state_to_partition[1]

        # Reorder partitions so start state's partition comes first
        if start_partition && start_partition != 0
          partitions[0], partitions[start_partition] = partitions[start_partition], partitions[0]
          state_to_partition = build_state_mapping(partitions)
        end

        # Build partition → new state mapping (partition 0 → state 1, etc.)
        partition_to_new_state = {}
        partitions.each_with_index { |_, idx| partition_to_new_state[idx] = idx + 1 }

        new_state_count = partitions.size + 1 # +1 for dead state 0
        new_transitions = Array.new(new_state_count * @class_count, 0)
        new_accept = {}

        partitions.each_with_index do |states, idx|
          new_state = idx + 1
          representative = states.first

          # Copy transitions using representative
          (0...@class_count).each do |cls|
            target = @transitions[(representative * @class_count) + cls]
            if target.zero?
              new_transitions[(new_state * @class_count) + cls] = 0
            else
              target_partition = state_to_partition[target]
              new_transitions[(new_state * @class_count) + cls] = partition_to_new_state[target_partition]
            end
          end

          # Copy accept status if representative is accepting
          new_accept[new_state] = @accept_states[representative] if @accept_states.key?(representative)
        end

        {
          state_count: new_state_count,
          transitions: new_transitions,
          accept_states: new_accept
        }
      end
    end
  end
end
