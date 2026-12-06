# frozen_string_literal: true

source "https://rubygems.org"

gemspec

group :development, :test do
  gem "benchmark" # Not a default gem since Ruby 4.0 (benchmark/*.rb)
  gem "benchmark-ips", "~> 2.12"
  gem "rake", "~> 13.0"
  gem "rake-compiler", "~> 1.2"
  gem "rb_sys", "~> 0.9", ">= 0.9.130" # For building Rust extension (0.9.130+: loadable bundles on recent Xcode)
  gem "rspec", "~> 3.12"
  gem "rubocop", "~> 1.60"
  gem "stackprof"
end
