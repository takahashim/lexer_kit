# frozen_string_literal: true

module LexerKit
  module TestSupport
    # Builds binary trie data for testing LexerKit::VM.match_trie
    #
    # @example
    #   trie = TrieBuilder.build([["if", 100], ["else", 101]])
    #   LexerKit::VM.match_trie(trie, "if x")
    #
    module TrieBuilder
      module_function

      # Build a binary trie from a list of literals.
      #
      # @param literals [Array<Array(String, Integer)>] pairs of [literal, action_ip]
      # @return [String] binary trie data suitable for match_trie
      #
      # Binary format:
      #   [4B node_count][4B edge_count][nodes...][edges...]
      #   Node: [4B edge_start][2B edge_len][2B order][4B action]
      #   Edge: [1B byte][4B child_idx]
      def build(literals)
        nodes = [{ edges: [], order: 0xFFFF, action: 0xFFFFFFFF }] # root

        literals.each_with_index do |(literal, action_ip), order|
          node_idx = 0
          literal.each_byte.with_index do |byte, i|
            existing_edge = nodes[node_idx][:edges].find { |e| e[:byte] == byte }
            if existing_edge
              node_idx = existing_edge[:child]
            else
              child_idx = nodes.size
              nodes << { edges: [], order: 0xFFFF, action: 0xFFFFFFFF }
              nodes[node_idx][:edges] << { byte: byte, child: child_idx }
              node_idx = child_idx
            end

            if i == literal.bytesize - 1
              nodes[node_idx][:order] = order
              nodes[node_idx][:action] = action_ip
            end
          end
        end

        serialize_trie(nodes)
      end

      # @api private
      def serialize_trie(nodes)
        edge_offset = 0
        serialized_nodes = nodes.map do |node|
          result = {
            edge_start: edge_offset,
            edge_len: node[:edges].size,
            order: node[:order],
            action: node[:action]
          }
          edge_offset += node[:edges].size
          result
        end

        serialized_edges = nodes.flat_map { |n| n[:edges] }

        data = [nodes.size, serialized_edges.size].pack("N2")
        serialized_nodes.each do |n|
          data << [n[:edge_start], n[:edge_len], n[:order], n[:action]].pack("NnnN")
        end
        serialized_edges.each do |e|
          data << [e[:byte]].pack("C")
          data << [e[:child]].pack("N")
        end

        data
      end
    end
  end
end
