# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/jobs/sql/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-jobs-sql"
  spec.authors       = ["Mankai contributors"]
  spec.license       = "MIT"
  spec.version       = Mankai::Jobs::SQL::VERSION.dup

  spec.summary       = "SQL database backend for mankai-jobs"
  spec.description   = <<~TEXT
    Stores jobs in your SQL database (PostgreSQL, MySQL 8+, MariaDB, SQLite) and runs them with
    worker, dispatcher and scheduler processes. Claims jobs with FOR UPDATE SKIP LOCKED.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-jobs-sql.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.metadata["hanami_diagnostics"] = "lib/mankai/jobs/sql/hanami_diagnostics.rb"

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "mankai-jobs", Mankai::Jobs::SQL::VERSION
  spec.add_runtime_dependency "sequel", "~> 5.70"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
