# frozen_string_literal: true

require_relative "ir/limits"
require_relative "ir/opcode"
require_relative "ir/instruction"
require_relative "ir/dfa_table"
require_relative "ir/jump_table"
require_relative "ir/constant_pool"
require_relative "ir/keyword_table"
require_relative "ir/serializer"
require_relative "ir/compiled_program"

module LexerKit
  # IR module contains intermediate representation types for the lexer VM.
  module IR
  end
end
