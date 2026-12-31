# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/jobs/sql/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-jobs-sql"
  spec.authors       = ["Mankai contributors"]
  spec.email         = ["thisis@ibrahimd.com"]
  spec.license       = "MIT"
  spec.version       = Mankai::Jobs::SQL::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"

  spec.summary       = "SQL database backend for mankai-jobs"
  spec.description   = <<~TEXT
    Stores jobs in your SQL database (PostgreSQL, MySQL 8+, MariaDB, SQLite) and runs them with
    worker, dispatcher and scheduler processes. Claims jobs with FOR UPDATE SKIP LOCKED.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-jobs-sql.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-jobs-sql"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-jobs-sql/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["hanami_diagnostics"] = "lib/mankai/jobs/sql/hanami_diagnostics.rb"

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-schema", "~> 1.13"
  spec.add_runtime_dependency "mankai-jobs", "~> 0.2.0"
  spec.add_runtime_dependency "sequel", "~> 5.70"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
