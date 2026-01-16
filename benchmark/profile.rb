#!/usr/bin/env ruby
# frozen_string_literal: true

# StackProf profiling for LexerKit
#
# Usage:
#   ruby benchmark/profile.rb [options]
#
# Options:
#   --lexer=json|ecmascript   Lexer to profile (default: json)
#   --size=N                  Test data size (default: 10000)
#   --mode=cpu|wall|object    Profiling mode (default: cpu)
#   --iterations=N            Number of iterations (default: 100)
#   --flamegraph              Generate flamegraph data
#
# Examples:
#   ruby benchmark/profile.rb
#   ruby benchmark/profile.rb --lexer=ecmascript --size=50000
#   ruby benchmark/profile.rb --flamegraph

require "bundler/setup"
require "stackprof"
require "fileutils"
require "lexer_kit"

# Parse command line options
options = {
  lexer: "json",
  size: 10_000,
  mode: :cpu,
  iterations: 100,
  flamegraph: false
}

ARGV.each do |arg|
  case arg
  when /^--lexer=(.+)$/
    options[:lexer] = Regexp.last_match(1)
  when /^--size=(\d+)$/
    options[:size] = Regexp.last_match(1).to_i
  when /^--mode=(cpu|wall|object)$/
    options[:mode] = Regexp.last_match(1).to_sym
  when /^--iterations=(\d+)$/
    options[:iterations] = Regexp.last_match(1).to_i
  when "--flamegraph"
    options[:flamegraph] = true
  when "--help", "-h"
    puts <<~HELP
      Usage: ruby benchmark/profile.rb [options]

      Options:
        --lexer=json|ecmascript   Lexer to profile (default: json)
        --size=N                  Test data size (default: 10000)
        --mode=cpu|wall|object    Profiling mode (default: cpu)
        --iterations=N            Number of iterations (default: 100)
        --flamegraph              Generate flamegraph data

      Examples:
        ruby benchmark/profile.rb
        ruby benchmark/profile.rb --lexer=ecmascript --size=50000
        ruby benchmark/profile.rb --flamegraph

      Flamegraph:
        After running with --flamegraph, generate the flamegraph with:
          stackprof --d3-flamegraph tmp/stackprof.dump > tmp/flamegraph.html
    HELP
    exit 0
  end
end

# Test data generators
module TestData
  def self.json(size)
    items = (0...size).map do |i|
      %("key#{i}": #{i}, "str#{i}": "value#{i}", "bool#{i}": #{i.even?})
    end
    "{\n  #{items.join(",\n  ")}\n}"
  end

  def self.javascript(size)
    lines = (0...size).map do |i|
      case i % 5
      when 0 then "const x#{i} = #{i};"
      when 1 then "let y#{i} = \"string#{i}\";"
      when 2 then "function fn#{i}(a, b) { return a + b; }"
      when 3 then "// comment #{i}"
      when 4 then "if (x#{i} > 0) { console.log(x#{i}); }"
      end
    end
    lines.join("\n")
  end
end

# Load lexer
lexer = case options[:lexer]
        when "json"
          path = File.expand_path("../examples/languages/json.rb", __dir__)
          LexerKit::CLI.load_builder(path).compile
        when "ecmascript"
          path = File.expand_path("../examples/languages/ecmascript.rb", __dir__)
          LexerKit::CLI.load_builder(path).compile
        else
          warn "Unknown lexer: #{options[:lexer]}"
          exit 1
        end

# Generate test data
input = case options[:lexer]
        when "json"
          TestData.json(options[:size])
        when "ecmascript"
          TestData.javascript(options[:size])
        end

input_kb = input.bytesize / 1024.0

puts "=" * 60
puts "LexerKit Profiling"
puts "=" * 60
puts
puts "Lexer:      #{options[:lexer]}"
puts "Size:       #{options[:size]} items (#{format('%.1f', input_kb)} KB)"
puts "Mode:       #{options[:mode]}"
puts "Iterations: #{options[:iterations]}"
puts

# Warmup
puts "Warming up..."
3.times do
  stream = lexer.stream(input)
  stream.advance until stream.eof?
end

# Profile
puts "Profiling..."
output_path = File.expand_path("../tmp/stackprof.dump", __dir__)
FileUtils.mkdir_p(File.dirname(output_path))

result = StackProf.run(mode: options[:mode], raw: options[:flamegraph]) do
  options[:iterations].times do
    stream = lexer.stream(input)
    stream.advance until stream.eof?
  end
end

# Save and report
StackProf::Report.new(result).print_text

if options[:flamegraph]
  File.binwrite(output_path, Marshal.dump(result))
  puts
  puts "-" * 60
  puts "Flamegraph data saved to: #{output_path}"
  puts "Generate flamegraph with:"
  puts "  stackprof --d3-flamegraph #{output_path} > tmp/flamegraph.html"
end

puts
puts "=" * 60
puts "Done"
puts "=" * 60
