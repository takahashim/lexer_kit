# frozen_string_literal: true

module LexerKit
  # Base error for all LexerKit errors
  class Error < StandardError; end

  # Raised when binary deserialization fails
  class InvalidBinaryError < Error; end
end
