# frozen_string_literal: true

require "tmpdir"
require "sequel"

module Mankai
  module Hardening
    # Connects to `DATABASE_URL` (when set and non-empty) or a per-PID SQLite temp file, applies
    # SQL gem migrations cleanly, and cleans up connections and temp files deterministically.
    class SQLSandbox
      attr_reader :db, :url

      def self.using_default_database?
        ENV.fetch("DATABASE_URL", "").empty?
      end

      def self.normalize_url(raw_url)
        if raw_url.match?(/\A(mysql2?|trilogy):/) && !raw_url.include?("fractional_seconds")
          "#{raw_url}#{raw_url.include?("?") ? "&" : "?"}fractional_seconds=true"
        else
          raw_url
        end
      end

      def self.connection_options(url, max_connections: 10)
        opts = {max_connections: max_connections, pool_timeout: 10, keep_reference: false}
        if url.start_with?("sqlite")
          opts[:after_connect] = ->(conn) { conn.busy_handler_timeout = 5000 }
        end
        opts
      end

      def self.with_database(schema:, tag: "hardening", max_connections: 10)
        sandbox = new(schema: schema, tag: tag, max_connections: max_connections)
        sandbox.setup
        yield sandbox
      ensure
        sandbox&.teardown
      end

      def initialize(schema:, tag: "hardening", max_connections: 10)
        ENV["PGGSSENCMODE"] ||= "disable" if RUBY_PLATFORM.include?("darwin")
        @schema = schema
        @using_default = self.class.using_default_database?
        @sqlite_path =
          if @using_default
            File.join(Dir.tmpdir, "mankai_#{tag}_#{Process.pid}_#{object_id}.sqlite3")
          end
        raw_url = @using_default ? "sqlite://#{@sqlite_path}" : ENV.fetch("DATABASE_URL")
        @url = self.class.normalize_url(raw_url)
        @max_connections = max_connections
        @db = nil
      end

      def setup
        @db = Sequel.connect(@url, **self.class.connection_options(@url, max_connections: @max_connections))
        apply_schema
        self
      end

      def teardown
        return unless @db

        @db.disconnect
      ensure
        if @sqlite_path && File.exist?(@sqlite_path)
          File.delete(@sqlite_path)
        end
      end

      def reset
        case @schema
        when :jobs
          Mankai::Jobs::SQL::Tables.new.to_h.values.reverse_each { |table| @db[table].delete }
        when :cache
          @db[Mankai::Cache::SQL::Store::DEFAULT_TABLE].delete
        when :sockets
          @db[Mankai::Sockets::SQL::Backend::DEFAULT_TABLE].delete
        when :workflows
          Mankai::Workflows::SQL::Tables.new.to_h.values.reverse_each { |table| @db[table].delete }
        end
      end

      def sqlite?
        @db.database_type == :sqlite
      end

      def postgres?
        @db.database_type == :postgres
      end

      def mysql?
        @db.database_type == :mysql
      end

      private

      def apply_schema
        case @schema
        when :jobs then apply_named_schema("mankai/jobs/sql") { [Mankai::Jobs::SQL::Migration, Mankai::Jobs::SQL::Tables.new.to_h.values.reverse] }
        when :cache then apply_named_schema("mankai/cache/sql") { [Mankai::Cache::SQL::Migration, [Mankai::Cache::SQL::Store::DEFAULT_TABLE]] }
        when :sockets then apply_named_schema("mankai/sockets/sql") { [Mankai::Sockets::SQL::Migration, [Mankai::Sockets::SQL::Backend::DEFAULT_TABLE]] }
        when :workflows then apply_named_schema("mankai/workflows/sql") { [Mankai::Workflows::SQL::Migration, Mankai::Workflows::SQL::Tables.new.to_h.values.reverse] }
        else
          raise ArgumentError, "Unknown hardening SQL schema: #{@schema.inspect}"
        end
      end

      def apply_named_schema(feature)
        require feature
        migration_class, tables = yield
        @db.drop_table?(*tables)
        migration_class.apply(@db)
      end
    end
  end
end
