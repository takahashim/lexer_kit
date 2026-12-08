# frozen_string_literal: true

# formal/fmspec/lexing.rb を、definitions.rb のすべての定義で検査する。
#
#   ruby -I "$FMSPEC_PATH/lib" formal/fmspec/check.rb
#
# 行き止まり（pos < n で、どの1歩も取れない状態）も誤りとして調べる。
require_relative "lexing"

failed = false
LexingDefinitions::DEFINITIONS.each_key do |name|
  next if ENV["ONLY"] && !ENV["ONLY"].split(",").include?(name.to_s)

  tables = LexingDefinitions.tables(name).merge(INPUTS: LexingDefinitions.inputs(name))
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  result = LexingSpec.with(**tables).check(deadlock: true)
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  puts format("%<name>-22s %<status>-10s %<states>6d states %<time>6.1fs",
              name: name, status: result.status, states: result.visited_states.to_i, time: elapsed)
  next if result.verified?

  failed = true
  puts result
end
exit(failed ? 1 : 0)
