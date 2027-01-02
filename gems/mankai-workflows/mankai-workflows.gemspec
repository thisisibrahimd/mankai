# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/workflows/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-workflows"
  spec.authors       = ["Mankai contributors"]
  spec.email         = ["thisis@ibrahimd.com"]
  spec.license       = "MIT"
  spec.version       = Mankai::Workflows::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-workflows"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-workflows/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.summary       = "Durable workflows for Hanami apps, built on mankai-jobs"
  spec.description   = <<~TEXT
    Long-lived, deterministic workflows with durable activities, timers, signals, queries,
    retries, and pluggable stores. Runs on top of mankai-jobs with a memory store for tests
    and SQL adapters such as mankai-workflows-sql for production.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-workflows.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-configurable", "~> 1.2"
  spec.add_runtime_dependency "dry-monads", "~> 1.6"
  spec.add_runtime_dependency "dry-schema", "~> 1.13"
  spec.add_runtime_dependency "dry-system", "~> 1.1"
  spec.add_runtime_dependency "mankai-id", "~> 0.1"
  spec.add_runtime_dependency "mankai-jobs", "~> 0.2"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
