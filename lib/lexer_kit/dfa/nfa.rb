# frozen_string_literal: true

module LexerKit
  module DFA
    # NFA represents a Non-deterministic Finite Automaton.
    # Built using Thompson's construction from regex AST.
    class NFA
      # Epsilon transition marker
      EPSILON = :epsilon

      attr_reader :start_state, :accept_state, :transitions, :token_id

      def initialize
        @states = 0
        @transitions = Hash.new { |h, k| h[k] = [] }
        @start_state = nil
        @accept_state = nil
        @token_id = nil
      end

      # Create a new state and return its ID
      def new_state
        state = @states
        @states += 1
        state
      end

      # Add a transition
      def add_transition(from, to, input)
        @transitions[from] << [input, to]
      end

      # Build NFA from regex AST
      # @param ast [RegexParser::*] AST node
      # @param token_id [Integer] token ID for accept state
      # @return [NFA]
      def self.from_ast(ast, token_id = 0)
        nfa = new
        start, accept = nfa.build(ast)
        nfa.finalize!(start_state: start, accept_state: accept, token_id: token_id)
        nfa
      end

      def finalize!(start_state:, accept_state:, token_id:)
        @start_state = start_state
        @accept_state = accept_state
        @token_id = token_id
      end

      # Build NFA fragment from AST node
      # Returns [start_state, accept_state]
      def build(node)
        case node
        when RegexParser::Literal
          build_literal(node)
        when RegexParser::CharClass
          build_char_class(node)
        when RegexParser::Any
          build_any
        when RegexParser::Concat
          build_concat(node)
        when RegexParser::Alternation
          build_alternation(node)
        when RegexParser::Quantifier
          build_quantifier(node)
        when RegexParser::Group
          build(node.child)
        else
          raise "unknown AST node: #{node.class}"
        end
      end

      # Compute epsilon closure of a set of states
      # @param states [Set<Integer>] initial states
      # @return [Set<Integer>] epsilon closure
      def epsilon_closure(states)
        closure = Set.new(states)
        worklist = states.to_a

        while (state = worklist.pop)
          @transitions[state].each do |input, target|
            if input == EPSILON && !closure.include?(target)
              closure << target
              worklist << target
            end
          end
        end

        closure
      end

      # Get all states reachable from a set of states on a given input
      # @param states [Set<Integer>] current states
      # @param input [Integer] input byte
      # @return [Set<Integer>] reachable states
      def move(states, input)
        result = Set.new
        states.each do |state|
          @transitions[state].each do |trans_input, target|
            result << target if trans_input == input
          end
        end
        result
      end

      # Compute the set of possible first bytes this NFA can match
      # @return [Set<Integer>] set of bytes (0-255)
      def first_byte_set
        closure = epsilon_closure(Set[@start_state])
        result = Set.new

        closure.each do |state|
          @transitions[state].each do |input, _target|
            result << input if input.is_a?(Integer)
          end
        end

        result
      end

      private

      def build_literal(node)
        return [new_state, new_state] if node.byte.nil? # empty

        start = new_state
        accept = new_state
        add_transition(start, accept, node.byte)
        [start, accept]
      end

      def build_char_class(node)
        start = new_state
        accept = new_state

        if node.negated
          # Negated: add transitions for all bytes NOT in the class
          included = Set.new
          node.ranges.each do |from, to|
            (from..to).each { |b| included << b }
          end
          (0..255).each do |byte|
            add_transition(start, accept, byte) unless included.include?(byte)
          end
        else
          # Normal: add transitions for all bytes in the class
          node.ranges.each do |from, to|
            (from..to).each do |byte|
              add_transition(start, accept, byte)
            end
          end
        end

        [start, accept]
      end

      def build_any
        start = new_state
        accept = new_state
        # Match any byte except newline (0x0A)
        (0..255).each do |byte|
          add_transition(start, accept, byte) unless byte == 0x0A
        end
        [start, accept]
      end

      def build_concat(node)
        return [new_state, new_state] if node.children.empty?

        fragments = node.children.map { |child| build(child) }

        # Chain fragments together with epsilon transitions
        fragments.each_cons(2) do |(_, accept), (next_start, _)|
          add_transition(accept, next_start, EPSILON)
        end

        [fragments.first[0], fragments.last[1]]
      end

      def build_alternation(node)
        start = new_state
        accept = new_state

        node.children.each do |child|
          child_start, child_accept = build(child)
          add_transition(start, child_start, EPSILON)
          add_transition(child_accept, accept, EPSILON)
        end

        [start, accept]
      end

      def build_quantifier(node)
        case [node.min, node.max]
        when [0, nil]  # *
          build_star(node.child)
        when [1, nil]  # +
          build_plus(node.child)
        when [0, 1]    # ?
          build_optional(node.child)
        else
          build_counted(node.child, node.min, node.max)
        end
      end

      def build_star(child_ast)
        start = new_state
        accept = new_state

        child_start, child_accept = build(child_ast)

        add_transition(start, child_start, EPSILON)
        add_transition(start, accept, EPSILON)
        add_transition(child_accept, child_start, EPSILON)
        add_transition(child_accept, accept, EPSILON)

        [start, accept]
      end

      def build_plus(child_ast)
        start = new_state
        accept = new_state

        child_start, child_accept = build(child_ast)

        add_transition(start, child_start, EPSILON)
        add_transition(child_accept, child_start, EPSILON)
        add_transition(child_accept, accept, EPSILON)

        [start, accept]
      end

      def build_optional(child_ast)
        start = new_state
        accept = new_state

        child_start, child_accept = build(child_ast)

        add_transition(start, child_start, EPSILON)
        add_transition(start, accept, EPSILON)
        add_transition(child_accept, accept, EPSILON)

        [start, accept]
      end

      def build_counted(child_ast, min, max)
        start = new_state
        current = start

        # Build min required copies
        min.times do
          child_start, child_accept = build(child_ast)
          add_transition(current, child_start, EPSILON)
          current = child_accept
        end

        accept = new_state
        add_transition(current, accept, EPSILON)

        if max.nil?
          # {n,} - min copies followed by star
          child_start, child_accept = build(child_ast)
          add_transition(current, child_start, EPSILON)
          add_transition(child_accept, child_start, EPSILON)
          add_transition(child_accept, accept, EPSILON)
        elsif max > min
          # {n,m} - min copies followed by (max-min) optional copies
          (max - min).times do
            child_start, child_accept = build(child_ast)
            add_transition(current, child_start, EPSILON)
            add_transition(current, accept, EPSILON)
            current = child_accept
            add_transition(current, accept, EPSILON)
          end
        end

        [start, accept]
      end
    end
  end
end
