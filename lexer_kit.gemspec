# frozen_string_literal: true

require_relative "lib/lexer_kit/version"

Gem::Specification.new do |spec|
  spec.name = "lexer_kit"
  spec.version = LexerKit::VERSION
  spec.authors = ["takahashim"]
  spec.email = ["takahashimm@gmail.com"]

  spec.summary = "A high-performance lexer toolkit for Ruby"
  spec.description = "LexerKit is a high performance lexer toolkit for Ruby"
  spec.homepage = "https://github.com/takahashim/lexer_kit"
  # vendor/nupur (a copy of Makiri's Nupur, built into the extension) is Apache-2.0
  spec.licenses = ["MIT", "Apache-2.0"]
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  # The Cargo workspace is built as a whole: its root manifest (with the release profile) and lockfile,
  # the core crate, the extension, and the copy of Nupur with its manifest and licenses.
  spec.files = Dir.glob(%w[
    lib/**/*.rb
    ext/**/*.{rb,rs,toml}
    crates/**/*.{rs,toml}
    vendor/nupur/**/*
    vendor/nupur.sha256
    Cargo.toml
    Cargo.lock
    exe/*
    LICENSE.txt
    README.md
  ]).select { |path| File.file?(path) }
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]
  spec.extensions = ["ext/lexer_kit_rust/extconf.rb"]

  spec.add_dependency "base64"
  # 0.9.130+: earlier versions clear the install name of the bundle, which dyld of recent Xcode rejects
  spec.add_dependency "rb_sys", "~> 0.9", ">= 0.9.130"
end
