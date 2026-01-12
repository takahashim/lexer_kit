# frozen_string_literal: true

module LexerKit
  module Core
    # DiagnosticError wraps a Diagnostic with optional source for rendering.
    class DiagnosticError < StandardError
      attr_reader :diagnostic, :source

      def initialize(message, source: nil, span: nil, level: :error, notes: nil)
        @source = source
        @diagnostic = Diagnostic.new(level: level, message: message, span: span, notes: notes) if source && span
        super(message)
      end

      def render(color: $stderr.tty?)
        return message unless @diagnostic && @source

        @diagnostic.render(@source, color: color)
      end

      def self.from_location(location, message, level: :error, notes: nil)
        return new(message) unless location&.path && File.file?(location.path)

        bytes = File.binread(location.path)
        source = Source.new(bytes, filename: location.path)
        span = source.span_for_line(location.lineno)
        new(message, source: source, span: span, level: level, notes: notes)
      rescue Errno::ENOENT, Errno::EACCES
        new(message)
      end
    end
  end
end
