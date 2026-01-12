# frozen_string_literal: true

module LexerKit
  # Base class for LexStream.
  # Do not instantiate directly - use CompiledProgram#stream instead.
  # The actual implementation is LexStreamNative (C extension).
  class LexStream
    def initialize(*)
      raise NotImplementedError, "Use lexer.stream(input) instead of LexStream.new"
    end
  end
end
