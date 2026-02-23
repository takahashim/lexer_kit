# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"
GEMSPEC = Gem::Specification.load("lexer_kit.gemspec")

RSpec::Core::RakeTask.new(:spec)

# Rust extension
require "rb_sys/extensiontask"

RbSys::ExtensionTask.new("lexer_kit_rust", GEMSPEC) do |ext|
  ext.lib_dir = "lib/lexer_kit_rust"
  ext.ext_dir = "ext/lexer_kit_rust"
  # Enables platform-specific native gem tasks (e.g. `rake native`).
  ext.cross_compile = true
end

task default: %i[compile spec]
