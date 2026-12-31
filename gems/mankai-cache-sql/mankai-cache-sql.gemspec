# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/cache/sql/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-cache-sql"
  spec.authors       = ["Mankai contributors"]
  spec.email         = ["thisis@ibrahimd.com"]
  spec.license       = "MIT"
  spec.version       = Mankai::Cache::SQL::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache-sql"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-cache-sql/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["hanami_diagnostics"] = "lib/mankai/cache/sql/hanami_diagnostics.rb"

  spec.summary       = "SQL database store for mankai-cache"
  spec.description   = <<~TEXT
    Keeps cache entries in a SQL table (PostgreSQL, MySQL 8+, MariaDB, SQLite), found by a
    64-bit key hash and expired oldest-first by age, entry count or total size.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-cache-sql.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "mankai-cache", "~> 0.1.0"
  spec.add_runtime_dependency "sequel", "~> 5.70"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
