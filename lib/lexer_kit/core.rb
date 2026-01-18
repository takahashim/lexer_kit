# frozen_string_literal: true

require_relative "core/span"
require_relative "core/source"
require_relative "core/diagnostic"
require_relative "core/token"

module LexerKit
  # Core module provides the foundational types shared by all lexer implementations.
  # These types are designed to be zero-allocation friendly and work with byte offsets.
  module Core
  end
end
