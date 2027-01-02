# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/jobs/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-jobs"
  spec.authors       = ["Mankai contributors"]
  spec.email         = ["thisis@ibrahimd.com"]
  spec.license       = "MIT"
  spec.version       = Mankai::Jobs::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-jobs"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-jobs/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.summary       = "Background jobs for Hanami apps, with swappable backends"
  spec.description   = <<~TEXT
    Jobs are plain container components with explicit settings and argument contracts.
    Enqueue them through an injected enqueuer, run them through a backend (memory, inline,
    async, or an adapter gem such as mankai-jobs-sql), and decide retries with an explicit policy.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-jobs.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "bigdecimal", ">= 3.1"
  spec.add_runtime_dependency "dry-configurable", "~> 1.2"
  spec.add_runtime_dependency "dry-monads", "~> 1.6"
  spec.add_runtime_dependency "dry-schema", "~> 1.13"
  spec.add_runtime_dependency "dry-system", "~> 1.1"
  spec.add_runtime_dependency "fugit", "~> 1.11"
  spec.add_runtime_dependency "mankai-id", "~> 0.1"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
