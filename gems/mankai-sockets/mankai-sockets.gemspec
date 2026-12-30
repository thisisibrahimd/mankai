# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "mankai/sockets/version"

Gem::Specification.new do |spec|
  spec.name          = "mankai-sockets"
  spec.authors       = ["Mankai contributors"]
  spec.license       = "MIT"
  spec.version       = Mankai::Sockets::VERSION.dup
  spec.homepage      = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["github_repo"] = "https://github.com/thisisibrahimd/mankai"
  spec.metadata["source_code_uri"] = "https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-sockets"
  spec.metadata["changelog_uri"] = "https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.summary       = "Websockets for Hanami apps, with swappable backends"
  spec.description   = <<~TEXT
    A websocket endpoint, channels and a dependency-free browser client for Hanami apps. Messages
    are validated frames; backends carry broadcasts between processes (an in-process one is built in,
    and mankai-sockets-sql adds a database-backed one).
  TEXT
  spec.files         = Dir["CHANGELOG.md", "LICENSE", "PROTOCOL.md", "README.md", "js/mankai-sockets.js",
    "mankai-sockets.gemspec", "lib/**/*"]
  spec.require_paths = ["lib"]

  spec.extra_rdoc_files = ["README.md", "PROTOCOL.md", "CHANGELOG.md", "LICENSE"]

  spec.required_ruby_version = ">= 3.3"

  spec.add_runtime_dependency "dry-monads", "~> 1.6"
  spec.add_runtime_dependency "dry-schema", "~> 1.13"
  spec.add_runtime_dependency "dry-system", "~> 1.1"
  spec.add_runtime_dependency "nio4r", "~> 2.7"
  spec.add_runtime_dependency "rack", ">= 3.0"
  spec.add_runtime_dependency "websocket-driver", "~> 0.9"
  spec.add_runtime_dependency "zeitwerk", "~> 2.6"
end
