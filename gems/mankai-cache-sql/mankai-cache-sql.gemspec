# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/cache/sql/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-cache-sql"
  spec.authors       = ["Mankai contributors"]
  spec.license       = "MIT"
  spec.version       = Mankai::Cache::SQL::VERSION.dup

  spec.summary       = "SQL database store for mankai-cache"
  spec.description   = <<~TEXT
    Keeps cache entries in a SQL table (PostgreSQL, MySQL 8+, MariaDB, SQLite), found by a
    64-bit key hash and expired oldest-first by age, entry count or total size.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-cache-sql.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "mankai-cache", Mankai::Cache::SQL::VERSION
  spec.add_runtime_dependency "sequel", "~> 5.70"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
