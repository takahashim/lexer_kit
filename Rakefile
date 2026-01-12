# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"
require "rake/extensiontask"

RSpec::Core::RakeTask.new(:spec)

Rake::ExtensionTask.new("lexer_kit_ext") do |ext|
  ext.lib_dir = "lib/lexer_kit"
  ext.ext_dir = "ext/lexer_kit"
end

task default: %i[compile spec]
