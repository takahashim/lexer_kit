# frozen_string_literal: true

module LexerKit
  # Base error for all LexerKit errors
  class Error < StandardError; end

  # ===========================================================================
  # Binary/File Errors
  # ===========================================================================

  # Raised when a program binary cannot be decoded, by the Ruby decoder or the native extension
  class InvalidBinaryError < Error; end

  # Raised when file integrity check fails (SHA256 mismatch, etc.)
  class IntegrityError < Error; end

  # ===========================================================================
  # User Input Errors (with diagnostic information)
  # ===========================================================================

  # Base class for errors with diagnostic information (source location, span, etc.)
  # Provides rich error messages with source code context.
  class DiagnosticError < Error
    attr_reader :diagnostic, :source

    def initialize(message, source: nil, span: nil, level: :error, notes: nil)
      @source = source
      @diagnostic = Core::Diagnostic.new(level: level, message: message, span: span, notes: notes) if source && span
      super(message)
    end

    def render(color: $stderr.tty?)
      return message unless @diagnostic && @source

      @diagnostic.render(@source, color: color)
    end

    def self.from_location(location, message, level: :error, notes: nil)
      return new(message) unless location&.path && File.file?(location.path)

      bytes = File.binread(location.path)
      source = Core::Source.new(bytes, filename: location.path)
      span = source.span_for_line(location.lineno)
      new(message, source: source, span: span, level: level, notes: notes)
    rescue Errno::ENOENT, Errno::EACCES
      new(message)
    end
  end

  # Raised during Builder DSL evaluation (invalid token definitions, etc.)
  class BuildError < DiagnosticError; end

  # Raised during compilation (IR generation, optimization, etc.)
  class CompileError < DiagnosticError; end

  # Raised during regex parsing
  class ParseError < DiagnosticError
    attr_reader :position

    def initialize(message, source: nil, position: nil)
      @position = position # character position (codepoint-based)
      span = source.span_for_char_index(position) if source && position
      super(message, source: source, span: span)
    end
  end

  # ===========================================================================
  # Runtime Errors
  # ===========================================================================

  # Raised when the native extension is required but not loaded
  class NativeExtensionError < Error; end

  # Raised during VM execution (stack overflow, infinite loop, etc.)
  class VMError < Error; end
end
