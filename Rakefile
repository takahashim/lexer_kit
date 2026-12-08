# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"
ROOT = __dir__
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

namespace :formal do
  desc "Check the fmspec specification of the lexing semantics (needs FMSPEC_PATH, a checkout of fmspec)"
  task :fmspec do
    fmspec = ENV.fetch("FMSPEC_PATH") { abort "Set FMSPEC_PATH to a checkout of fmspec (with its extension compiled)." }
    ruby "-I", File.join(fmspec, "lib"), "formal/fmspec/check.rb"
  end

  desc "Test the lexer against the fmspec specification of the lexing semantics (needs FMSPEC_PATH)"
  task conformance: :compile do
    fmspec = ENV.fetch("FMSPEC_PATH") { abort "Set FMSPEC_PATH to a checkout of fmspec (with its extension compiled)." }
    ruby "-I", "lib", "-I", File.join(fmspec, "lib"), "formal/fmspec/conformance.rb"
  end
end

task default: %i[compile spec]

# rustfmt and clippy cover our own crates. The copy of Nupur (vendor/nupur) is never edited, so it is not linted here.
OWN_CRATES = %w[lexer_kit_core lexer_kit_rust].freeze

namespace :rust do
  desc "Check our crates with rustfmt and clippy"
  task :lint do
    packages = OWN_CRATES.flat_map { |name| ["-p", name] }
    sh "cargo", "fmt", *packages, "--check", chdir: ROOT
    sh "cargo", "clippy", *packages, "--all-targets", "--", "-D", "warnings", chdir: ROOT
  end
end
