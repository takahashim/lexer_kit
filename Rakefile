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
  # Cross-compilation is driven by the RUBY_TARGET env var, set inside the
  # rb-sys-dock container (oxidize-rb/actions/cross-gem in CI). It produces
  # versionless platform gems such as arm64-darwin / x86_64-linux.
end

desc "Run TLA+ formal specifications through the TLC model checker"
task :formal do
  sh "./formal/tla/check.sh"
end

task default: %i[compile spec]
