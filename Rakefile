# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

# Rust extension
require "rb_sys/extensiontask"

RbSys::ExtensionTask.new("lexer_kit_rust") do |ext|
  ext.lib_dir = "lib/lexer_kit_rust"
  ext.ext_dir = "ext/lexer_kit_rust"
end

task default: %i[compile spec]
