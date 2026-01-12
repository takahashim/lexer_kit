# frozen_string_literal: true

module LexerKit
  module Core
    # Span represents a range in the input as byte offsets.
    # It uses a half-open interval [start, start+len).
    class Span
      attr_reader :start, :len

      # @param start [Integer] start byte offset (0-based)
      # @param len [Integer] length in bytes
      def initialize(start, len)
        @start = start
        @len = len
      end

      # End position (exclusive)
      # @return [Integer]
      def end
        @start + @len
      end

      # Check if span is empty
      # @return [Boolean]
      def empty?
        @len == 0
      end

      # Check if this span fully covers another span
      # @param other [Span]
      # @return [Boolean]
      def cover?(other)
        @start <= other.start && self.end >= other.end
      end

      # Check if this span overlaps with another span
      # @param other [Span]
      # @return [Boolean]
      def overlap?(other)
        @start < other.end && self.end > other.start
      end

      # Create a new span that merges this and another span
      # @param other [Span]
      # @return [Span]
      def merge(other)
        new_start = [@start, other.start].min
        new_end = [self.end, other.end].max
        Span.new(new_start, new_end - new_start)
      end

      # Extract the text from a byte string
      # @param bytes [String] source bytes (BINARY encoding)
      # @return [String]
      def slice(bytes)
        bytes.byteslice(@start, @len)
      end

      def ==(other)
        other.is_a?(Span) && @start == other.start && @len == other.len
      end

      def eql?(other)
        self == other
      end

      def hash
        [@start, @len].hash
      end

      def to_s
        "#{@start}..#{self.end}"
      end

      def inspect
        "#<LexerKit::Core::Span #{self}>"
      end
    end
  end
end
