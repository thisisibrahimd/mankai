# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/cache/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-cache"
  spec.authors       = ["Mankai contributors"]
  spec.email         = ["thisis@ibrahimd.com"]
  spec.license       = "MIT"
  spec.version       = Mankai::Cache::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-cache/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.summary       = "Caching for Hanami apps, with swappable stores"
  spec.description   = <<~TEXT
    A cache component you inject: read, write and fetch values with expiry and versions, backed by
    a store (memory, file, or an adapter gem such as mankai-cache-sql), plus a template helper for
    caching parts of a page.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-cache.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-system", "~> 1.1"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
