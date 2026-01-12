# frozen_string_literal: true

require "mkmf"

# Compiler optimization flags
$CFLAGS << " -O3 -std=c99"

create_makefile("lexer_kit/lexer_kit_ext")
