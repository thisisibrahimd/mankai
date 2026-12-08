# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/id/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-id"
  spec.authors       = ["Mankai contributors"]
  spec.license       = "MIT"
  spec.version       = Mankai::ID::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-id"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-id/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.summary       = "Time-ordered, prefixed identifiers for Mankai gems"
  spec.description   = <<~TEXT
    Lowercase ULIDs that sort by creation time, with optional lowercase prefixes such as run_ or
    job_, deterministic generation for replay, parsing that returns Results, and binary
    conversion. No Hanami dependency.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-id.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-monads", "~> 1.6"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
