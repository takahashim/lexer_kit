# frozen_string_literal: true

require_relative "format/lkt1"
require_relative "format/lkb1"

module LexerKit
  # Format provides file format implementations for lexer programs.
  # Supports LKT1 (JSON-based) and LKB1 (binary) formats.
  #
  # @example Loading a lexer
  #   program = LexerKit::Format::LKT1.load("lexer.lkt1").program
  #   program = LexerKit::Format::LKB1.load("lexer.lkb1").program
  #
  # @example Saving a lexer
  #   LexerKit::Format::LKT1.save(program, path: "lexer.lkt1")
  #   LexerKit::Format::LKB1.save(program, path: "lexer.lkb1")
  module Format
  end
end
