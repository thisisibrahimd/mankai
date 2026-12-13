# frozen_string_literal: true

require "tmpdir"
require "sequel"

# Messages are written with the context's UTC clock.
Sequel.database_timezone = :utc
Sequel.application_timezone = :utc

# On macOS, libpq's GSSAPI setup crashes forked children (the fork specs), so skip GSS encryption
# unless the environment chooses otherwise.
ENV["PGGSSENCMODE"] ||= "disable" if RUBY_PLATFORM.include?("darwin")

USING_DEFAULT_DATABASE = ENV.fetch("DATABASE_URL", "").empty?
DEFAULT_DATABASE_URL = "sqlite://#{Dir.tmpdir}/mankai_sockets_test_#{Process.pid}.sqlite3".freeze
DATABASE_URL = (USING_DEFAULT_DATABASE ? DEFAULT_DATABASE_URL : ENV.fetch("DATABASE_URL")).then do |url|
  # MySQL/MariaDB need this for sub-second message times.
  if url.match?(/\A(mysql2?|trilogy):/) && !url.include?("fractional_seconds")
    "#{url}#{url.include?("?") ? "&" : "?"}fractional_seconds=true"
  else
    url
  end
end

CONNECTION_OPTIONS = {max_connections: 10, pool_timeout: 10}.merge(
  DATABASE_URL.start_with?("sqlite") ? {after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }} : {}
).freeze
DB = Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS)
DB.drop_table?(Mankai::Sockets::SQL::Backend::DEFAULT_TABLE)
Mankai::Sockets::SQL::Migration.apply(DB)

SPEC_PARENT_PID = Process.pid
at_exit do
  next unless Process.pid == SPEC_PARENT_PID

  DB.disconnect
  File.delete(DATABASE_URL.delete_prefix("sqlite://")) if USING_DEFAULT_DATABASE
end
