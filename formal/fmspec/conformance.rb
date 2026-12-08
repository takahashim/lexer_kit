# frozen_string_literal: true

# formal/fmspec/lexing.rb と、LexerKit の stream を照合する。
#
#   ruby -I lib -I "$FMSPEC_PATH/lib" formal/fmspec/conformance.rb
#
# definitions.rb の各定義から DSL の定義を作ってコンパイルし、仕様の到達可能な状態と入力の組を覆う操作列で照合する。
# 実装は load で入力全体を stream で読み、finish の後に、読んだトークンの列、終わったときの stack、
# 閉じていない scan_until を見せる。
require "lexer_kit"
require_relative "lexing"

# 照合での実装の側。
class LexContext
  def initialize(name, program, inputs)
    @name = name
    @program = program
    @inputs = inputs
    @tokens = []
    @done = false
  end

  attr_reader :done

  def load(index)
    stream = @program.stream(@inputs.fetch(index).pack("C*"))
    until stream.eof?
      @tokens << [LexingDefinitions.name_number(stream.token_name), stream.start, stream.len]
      stream.advance
    end
    @stack = [0, *stream.end_modes.map { |name| LexingDefinitions.mode_number(@name, name) }]
    @unclosed = stream.unclosed ? LexingDefinitions.name_number(stream.unclosed) : LexingDefinitions::NO_RULE
  end

  def finish = @done = true
  def result = @done ? @tokens : []
  def result_stack = @done ? @stack : [0]
  def result_unclosed = @done ? @unclosed : LexingDefinitions::NO_RULE
end

def compile_definition(name)
  source = LexingDefinitions.dsl(name)
  LexerKit.build { instance_eval(source) }.compile
end

failed = false
LexingDefinitions::DEFINITIONS.each do |name, definition|
  next if ENV["ONLY"] && !ENV["ONLY"].split(",").include?(name.to_s)

  inputs = LexingDefinitions.inputs(name)
  model = LexingSpec.with(**LexingDefinitions.tables(name), INPUTS: inputs)
  program = compile_definition(name)
  binding = model.bind do
    setup { LexContext.new(name, program, inputs) }
    command(:load) { |context, w:| context.load(w) }
    command(:step) { |_context, i:, l:| [i, l] }
    command(:invalid) { |_context| nil }
    command(:delimited) { |_context| nil }
    command(:finish, method: :finish)
    observe(:done, method: :done)
    observe(:result, method: :result)
    observe(:result_stack, method: :result_stack)
    observe(:result_unclosed, method: :result_unclosed)
  end
  result = model.test(binding, paths: true, steps: 8)
  known = definition[:known]
  puts format("%<name>-22s %<status>-20s %<note>s", name: name, status: result.status, note: known ? "既知の不一致：#{known}" : "")
  if known
    unless result.status == :passed
      puts result.to_s.gsub(/^/, "  ") if ENV["VERBOSE"]
      next
    end

    puts "  既知の不一致が起きなくなった。definitions.rb の known を消す。"
  else
    next if result.status == :passed

    puts result
  end
  failed = true
end
exit(failed ? 1 : 0)
