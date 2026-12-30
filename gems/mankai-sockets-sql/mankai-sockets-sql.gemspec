# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/sockets/sql/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-sockets-sql"
  spec.authors       = ["Mankai contributors"]
  spec.license       = "MIT"
  spec.version       = Mankai::Sockets::SQL::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-sockets-sql"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets-sql/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["hanami_diagnostics"] = "lib/mankai/sockets/sql/hanami_diagnostics.rb"

  spec.summary       = "Database-backed broadcasts for mankai-sockets"
  spec.description   = <<~TEXT
    A mankai-sockets backend that carries broadcasts between processes through a database table,
    with a polling listener, retention trimming and an installer for Hanami apps.
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "README.md", "mankai-sockets-sql.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-schema", "~> 1.13"
  spec.add_runtime_dependency "mankai-sockets", "~> 0.1.0"
  spec.add_runtime_dependency "sequel", "~> 5.70"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
