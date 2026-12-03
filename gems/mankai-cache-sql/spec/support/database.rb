# frozen_string_literal: true

require "tmpdir"

# Run against SQLite (default) or any database URL:
#   DATABASE_URL=postgres:///mankai_cache_test bundle exec rspec
# An empty DATABASE_URL counts as unset, so `make test/cache-sql` can always pass it through.
USING_DEFAULT_DATABASE = ENV.fetch("DATABASE_URL", "").empty?
DEFAULT_DATABASE_URL = "sqlite://#{Dir.tmpdir}/mankai_cache_test_#{Process.pid}.sqlite3".freeze
DATABASE_URL = USING_DEFAULT_DATABASE ? DEFAULT_DATABASE_URL : ENV.fetch("DATABASE_URL")

# On SQLite, wait for locks without stalling other threads, as the README asks apps to.
CONNECTION_OPTIONS = {max_connections: 10, pool_timeout: 10}.merge(
  DATABASE_URL.start_with?("sqlite") ? {after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }} : {}
).freeze
DB = Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS)
DB.drop_table?(Mankai::Cache::SQL::Store::DEFAULT_TABLE)
Mankai::Cache::SQL::Migration.apply(DB)

SPEC_PARENT_PID = Process.pid
at_exit do
  next unless Process.pid == SPEC_PARENT_PID

  DB.disconnect
  File.delete(DATABASE_URL.delete_prefix("sqlite://")) if USING_DEFAULT_DATABASE
end
