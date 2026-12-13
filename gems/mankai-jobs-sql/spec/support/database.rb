# frozen_string_literal: true

require "tmpdir"
require "sequel"

# The gem stores times in UTC; keep the test connection's timezone neutral to the host.
Sequel.database_timezone = :utc
Sequel.application_timezone = :utc

# On macOS, libpq's GSSAPI setup crashes forked children (the fork specs), so skip GSS encryption
# unless the environment chooses otherwise.
ENV["PGGSSENCMODE"] ||= "disable" if RUBY_PLATFORM.include?("darwin")

# Run against SQLite (default) or any database URL:
#   DATABASE_URL=postgres:///mankai_jobs_test bundle exec rspec
# An empty DATABASE_URL counts as unset, so `make test/sql` can always pass it through.
USING_DEFAULT_DATABASE = ENV.fetch("DATABASE_URL", "").empty?
DEFAULT_DATABASE_URL = "sqlite://#{Dir.tmpdir}/mankai_jobs_test_#{Process.pid}.sqlite3".freeze
DATABASE_URL = (USING_DEFAULT_DATABASE ? DEFAULT_DATABASE_URL : ENV.fetch("DATABASE_URL")).then do |url|
  # MySQL/MariaDB need this for sub-second times, as the README explains.
  if url.match?(/\A(mysql2?|trilogy):/) && !url.include?("fractional_seconds")
    "#{url}#{url.include?("?") ? "&" : "?"}fractional_seconds=true"
  else
    url
  end
end

# On SQLite, wait for locks without stalling other threads, as the README asks apps to.
CONNECTION_OPTIONS = {max_connections: 20, pool_timeout: 10}.merge(
  DATABASE_URL.start_with?("sqlite") ? {after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }} : {}
).freeze
DB = Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS)
DB.drop_table?(*Mankai::Jobs::SQL::Tables.new.to_h.values.reverse)
Mankai::Jobs::SQL::Migration.apply(DB)

SPEC_PARENT_PID = Process.pid
at_exit do
  next unless Process.pid == SPEC_PARENT_PID

  DB.disconnect
  File.delete(DATABASE_URL.delete_prefix("sqlite://")) if USING_DEFAULT_DATABASE
end
