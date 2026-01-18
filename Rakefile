# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"
require "rake/extensiontask"

RSpec::Core::RakeTask.new(:spec)

# C extension
Rake::ExtensionTask.new("lexer_kit_ext") do |ext|
  ext.lib_dir = "lib/lexer_kit"
  ext.ext_dir = "ext/lexer_kit"
end

# Rust extension (optional, requires rb_sys)
begin
  require "rb_sys/extensiontask"

  RbSys::ExtensionTask.new("lexer_kit_rust") do |ext|
    ext.lib_dir = "lib/lexer_kit_rust"
    ext.ext_dir = "ext/lexer_kit_rust"
  end
rescue LoadError
  # rb_sys not available, skip Rust extension
  task :compile_rust do
    warn "rb_sys not available, skipping Rust extension"
  end
end

task default: %i[compile spec]
