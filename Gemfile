# frozen_string_literal: true

source "https://rubygems.org"

gem "mankai-jobs", path: "gems/mankai-jobs"
gem "mankai-jobs-sql", path: "gems/mankai-jobs-sql"
gem "mankai-cache", path: "gems/mankai-cache"
gem "mankai-cache-sql", path: "gems/mankai-cache-sql"

group :development, :test do
  gem "rspec", "~> 3.13"
  gem "sqlite3", ">= 2.0"
  gem "pg", ">= 1.5"
  gem "trilogy", ">= 2.9" # MySQL and MariaDB
  gem "rom-sql", "~> 3.6"
  gem "dry-monitor", "~> 1.0"
  gem "dry-operation", ">= 1.0"
  gem "dry-logger", "~> 1.0"
end

group :tools do
  gem "rubocop"
end
