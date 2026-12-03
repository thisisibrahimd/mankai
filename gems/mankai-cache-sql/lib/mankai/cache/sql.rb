# frozen_string_literal: true

require "sequel"
require "zeitwerk"
require "mankai/cache"

module Mankai
  class Cache
    # SQL store for mankai-cache.
    #
    # @api public
    # @since 0.1.0
    module SQL
      # @api private
      # @since 0.1.0
      def self.gem_loader
        @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
          root = File.expand_path("../..", __dir__)
          loader.tag = "mankai-cache-sql"
          loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-cache-sql.rb")
          loader.push_dir(root)
          loader.ignore(
            "#{root}/mankai-cache-sql.rb",
            "#{root}/mankai/cache/sql/version.rb",
            "#{root}/mankai/cache/sql/templates"
          )
          loader.inflector.inflect("sql" => "SQL")
        end
      end

      gem_loader.setup
      require_relative "sql/version"

      # A store factory for the provider:
      #
      #   config.store = Mankai::Cache::SQL.store(max_age: 7 * 86_400)
      #
      # @param gateway [String, ROM::Gateway, Sequel::Database] a container key (default
      #   "db.gateway"; use "db.gateways.cache" for a separate database), a ROM gateway, or a
      #   Sequel::Database
      # @param options see Store#initialize
      #
      # @api public
      # @since 0.1.0
      def self.store(gateway: "db.gateway", **options)
        ->(container) { Store.new(db: database(gateway, container), **options) }
      end

      # @api private
      # @since 0.1.0
      def self.database(gateway, container)
        gateway = container[gateway] if gateway.is_a?(String)
        gateway = gateway.connection if gateway.respond_to?(:connection) && !gateway.is_a?(Sequel::Database)
        if gateway.is_a?(Sequel::Database)
          warn_about_sqlite_locking(gateway)
          return gateway
        end

        raise ConfigurationError,
          "gateway must be a container key, a ROM gateway or a Sequel::Database, got #{gateway.inspect}"
      end

      # See the README: a SQLite connection waiting for a lock otherwise stalls every thread.
      #
      # @api private
      # @since 0.1.0
      def self.warn_about_sqlite_locking(db)
        return unless db.database_type == :sqlite && db.opts[:after_connect].nil?

        warn "[mankai-cache] SQLite connections hold Ruby's global lock while waiting for a database lock, " \
          "stalling other threads (such as background expiry). Add after_connect: ->(conn) " \
          "{ conn.busy_handler_timeout = 5000 } to the database's connection options (see the mankai-cache-sql README)."
      end
    end
  end
end
