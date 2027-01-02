# frozen_string_literal: true

source "https://rubygems.org"

gem "mankai-id", path: "gems/mankai-id"
gem "mankai-jobs", path: "gems/mankai-jobs"
gem "mankai-jobs-sql", path: "gems/mankai-jobs-sql"
gem "mankai-cache", path: "gems/mankai-cache"
gem "mankai-cache-sql", path: "gems/mankai-cache-sql"
gem "mankai-sockets", path: "gems/mankai-sockets"
gem "mankai-sockets-sql", path: "gems/mankai-sockets-sql"
gem "mankai-workflows", path: "gems/mankai-workflows"
gem "mankai-workflows-sql", path: "gems/mankai-workflows-sql"

group :development, :test do
  gem "puma", ">= 7.1" # real-socket integration specs
  gem "rspec", "~> 3.13"
  gem "sqlite3", ">= 2.0"
  gem "pg", ">= 1.5"
  gem "trilogy", ">= 2.9" # MySQL and MariaDB
  gem "rom-sql", "~> 3.6"
  gem "dry-monitor", "~> 1.0"
  gem "dry-operation", ">= 1.0"
  gem "dry-logger", "~> 1.4"
end

group :tools do
  gem "reek"
  gem "rubocop"
  gem "rubocop-performance"
  gem "rubocop-rspec"
end
