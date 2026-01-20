# frozen_string_literal: true

require_relative "lib/lexer_kit/version"

Gem::Specification.new do |spec|
  spec.name = "lexer_kit"
  spec.version = LexerKit::VERSION
  spec.authors = ["LexerKit Authors"]
  spec.email = ["takahashimm@gmail.com"]

  spec.summary = "A high-performance lexer toolkit for Ruby"
  spec.description = "LexerKit provides a unified VM/IR architecture for building fast lexers, supporting both DFA-based and template-based tokenization."
  spec.homepage = "https://github.com/takahashim/lexer_kit"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = 'true'

  spec.files = Dir.glob(%w[
    lib/**/*.rb
    ext/**/*.{rb,rs,toml}
    exe/*
    LICENSE.txt
    README.md
  ])
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]
  spec.extensions = ["ext/lexer_kit_rust/extconf.rb"]

  spec.add_dependency "base64"
end
