# frozen_string_literal: true

module LexerKit
  # Builds and encodes trie data structures for literal matching.
  #
  # ## Value Constraints
  #
  # - order: 0..MAX_ORDER (ORDER_UNSET is reserved for unset values)
  # - action_ip: 0..0xFFFFFFFF (ACTION_UNSET used for non-terminal nodes)
  #
  # ## Label Resolution
  #
  # labels hash must have Symbol keys only (Integer keys are ambiguous with direct offsets).
  # Resolution order:
  # 1. If action_ref is in labels hash, use mapped value
  # 2. If action_ref is Symbol not in labels, raise ArgumentError
  # 3. If action_ref is Integer, use directly as offset
  #
  class Trie
    ORDER_UNSET = 0xFFFF
    MAX_ORDER = 0xFFFE
    ACTION_UNSET = 0xFFFFFFFF
    MAX_EDGE_COUNT = 0xFFFF

    def initialize(entries)
      @trie = build_trie(entries)
    end

    def encode(labels: nil)
      encode_trie(@trie, labels || {})
    end

    def self.build(entries)
      trie_entries = entries.map.with_index do |(literal, action_ip), index|
        [literal, index, action_ip]
      end
      new(trie_entries).encode
    end

    Node = Struct.new(:edges, :order, :action_ref, keyword_init: true) do
      def initialize(edges: {}, order: nil, action_ref: nil)
        super
      end
    end

    NodeEntry = Struct.new(:edge_start, :edge_count, :order, :action_ref, keyword_init: true)
    TrieData = Struct.new(:nodes, :edges, keyword_init: true)

    private

    def build_trie(entries)
      nodes = [Node.new]

      entries.each do |literal, order, action_ref|
        validate_literal(literal)
        validate_order(order)

        bytes = literal.b
        node_idx = 0

        bytes.each_byte do |byte|
          node = nodes[node_idx]
          child = node.edges[byte]

          unless child
            child = nodes.size
            node.edges[byte] = child
            nodes << Node.new
          end

          node_idx = child
        end

        node = nodes[node_idx]
        if node.order.nil? || order < node.order
          node.order = order
          node.action_ref = action_ref
        end
      end

      # NOTE: O(E log E) per node due to Hash#sort, but acceptable for typical
      # literal counts. For very large trie (>10k literals), consider optimization.
      edge_list = []
      node_entries = nodes.map do |node|
        edge_start = edge_list.size
        edge_count = node.edges.size

        validate_edge_count(edge_count)

        node.edges.sort.each { |byte, child| edge_list << [byte, child] }
        NodeEntry.new(
          edge_start: edge_start,
          edge_count: edge_count,
          order: node.order,
          action_ref: node.action_ref
        )
      end

      TrieData.new(nodes: node_entries, edges: edge_list)
    end

    def encode_trie(trie, labels)
      validate_labels(labels)

      nodes = trie.nodes
      edges = trie.edges

      parts = []
      parts << [nodes.size].pack("L>")
      parts << [edges.size].pack("L>")

      nodes.each do |node|
        order = node.order || ORDER_UNSET

        action = if node.action_ref.nil?
                   ACTION_UNSET
                 elsif node.action_ref.is_a?(Symbol)
                   labels.fetch(node.action_ref) do
                     raise ArgumentError, "Unknown label: #{node.action_ref}"
                   end
                 else
                   node.action_ref
                 end

        validate_action_ip(action)

        parts << [node.edge_start, node.edge_count, order, action].pack("L>S>S>L>")
      end

      edges.each do |byte, child_idx|
        parts << [byte, child_idx].pack("CL>")
      end

      parts.join.force_encoding(Encoding::ASCII_8BIT)
    end

    def validate_literal(literal)
      raise ArgumentError, "literal must be a non-empty string, got: #{literal.inspect}" if literal.nil? || literal.empty?
    end

    def validate_order(order)
      return if order.is_a?(Integer) && order >= 0 && order <= MAX_ORDER

      raise ArgumentError, "order must be in range 0..#{format('0x%X', MAX_ORDER)} (#{format('0x%X', ORDER_UNSET)} reserved), got: #{order.inspect}"
    end

    def validate_edge_count(count)
      return if count >= 0 && count <= MAX_EDGE_COUNT

      raise ArgumentError, "edge_count must fit in 16-bit unsigned integer, got: #{count}"
    end

    def validate_action_ip(action_ip)
      # ACTION_UNSET is allowed as the reserved "unset" value for non-terminal nodes
      return if action_ip.is_a?(Integer) && action_ip >= 0 && action_ip <= ACTION_UNSET

      raise ArgumentError, "action_ip must be in range 0..0x#{ACTION_UNSET.to_s(16).upcase} (32-bit unsigned), got: #{action_ip.inspect}"
    end

    def validate_labels(labels)
      return if labels.empty?

      # Check for Integer keys (ambiguous with direct offsets)
      integer_keys = labels.keys.select { |k| k.is_a?(Integer) }
      return if integer_keys.empty?

      raise ArgumentError, "labels must have Symbol keys only (Integer keys are ambiguous), found Integer keys: #{integer_keys.inspect}"
    end
  end
end
