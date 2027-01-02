# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/workflows/sql/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-workflows-sql"
  spec.authors       = ["Mankai contributors"]
  spec.email         = ["thisis@ibrahimd.com"]
  spec.license       = "MIT"
  spec.version       = Mankai::Workflows::SQL::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"

  spec.summary       = "SQL database store for mankai-workflows"
  spec.description   = <<~TEXT
    Stores durable workflow runs, open runs, event history, activities, timers, updates, and
    typed search attributes in your SQL database (PostgreSQL, MySQL 8+, MariaDB, SQLite),
    sharing mankai-jobs-sql's transaction database for atomic commits.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-workflows-sql.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-workflows-sql"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-workflows-sql/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["hanami_diagnostics"] = "lib/mankai/workflows/sql/hanami_diagnostics.rb"

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-monads", "~> 1.6"
  spec.add_runtime_dependency "mankai-workflows", "~> 0.1.0"
  spec.add_runtime_dependency "sequel", "~> 5.70"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
