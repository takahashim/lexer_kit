# frozen_string_literal: true

module CompatibilityHelpers
  LANGUAGES = %w[json graphql proto ecmascript].freeze
  FIXTURES = %w[smoke multiline utf8 edge].freeze

  FIXTURE_DIR = File.expand_path("../fixtures/compat", __dir__)
  EXAMPLES_DIR = File.expand_path("../../examples/languages", __dir__)

  def load_language_lexer(language)
    path = File.join(EXAMPLES_DIR, "#{language}.rb")
    LexerKit.load_builder(path).compile
  end

  def read_fixture(language, fixture)
    return "" if fixture == "empty"

    path = File.join(FIXTURE_DIR, language, "#{fixture}.txt")
    File.read(path)
  end

  def read_shared_fixture(fixture)
    path = File.join(FIXTURE_DIR, "shared", "#{fixture}.txt")
    File.read(path)
  end

  # Collect tokens using C backend
  # @param program [LexerKit::IR::CompiledProgram] compiled program (must have load_native! called)
  # @param input [String] input to lex
  # @return [Array<Array(Integer, Integer, Integer)>] array of [token_id, start, length]
  def collect_c_tokens(program, input)
    tokens = []
    program.lowlevel_each(input) { |tok, s, l| tokens << [tok, s, l] }
    tokens
  end

  # Collect tokens using Rust backend
  # @param rust_program [LexerKit::RustVM::CompiledProgram] Rust-wrapped program
  # @param input [String] input to lex
  # @return [Array<Array(Integer, Integer, Integer)>] array of [token_id, start, length]
  def collect_rust_tokens(rust_program, input)
    rust_program.lex_all(input)
  end

  # Collect tokens from a stream
  # @param stream [LexStreamNative, RustVM::RustLexStream] stream object
  # @return [Array<Array(Integer, Integer, Integer)>] array of [token_id, start, length]
  def collect_stream_tokens(stream)
    tokens = []
    until stream.eof?
      tokens << [stream.token_id, stream.start, stream.len]
      stream.advance
    end
    tokens
  end

  # Collect tokens from a FastLexStream
  # @param handle [LexerKit::IR::RustHandle] Rust handle
  # @param input [String] input to lex
  # @return [Array<Array(Integer, Integer, Integer)>] array of [token_id, start, length]
  def collect_fast_stream_tokens(handle, input)
    stream = handle.create_fast_stream(input)
    tokens = []
    until stream.eof?
      tokens << [stream.token_id, stream.start, stream.len]
      stream.advance
    end
    tokens
  end

  def diff_message(c_tokens, rust_tokens, input, description)
    msg = []
    msg << "Input: #{description || input.inspect[0..100]}"
    msg << "C tokens: #{c_tokens.size}, Rust tokens: #{rust_tokens.size}"

    c_tokens.zip(rust_tokens).each_with_index do |(c, r), i|
      if c != r
        msg << "First difference at index #{i}:"
        msg << "  C:    #{c.inspect}"
        msg << "  Rust: #{r.inspect}"
        break
      end
    end

    if c_tokens.size != rust_tokens.size
      shorter = [c_tokens.size, rust_tokens.size].min
      msg << "Length difference: C has #{c_tokens.size}, Rust has #{rust_tokens.size}"
      if c_tokens.size > rust_tokens.size
        msg << "Extra C tokens: #{c_tokens[shorter..shorter + 2].inspect}"
      else
        msg << "Extra Rust tokens: #{rust_tokens[shorter..shorter + 2].inspect}"
      end
    end

    msg.join("\n")
  end
end

RSpec.configure do |config|
  config.include CompatibilityHelpers
end
