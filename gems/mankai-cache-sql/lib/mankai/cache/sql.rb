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
            "#{root}/mankai/cache/sql/hanami_diagnostics.rb",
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
      # @param logger_key [String] container key for the logger, used when present
      # @param notifications_key [String] container key for the notifications bus, used when present
      # @param options see Store#initialize
      #
      # @api public
      # @since 0.1.0
      def self.store(gateway: "db.gateway", logger_key: "logger", notifications_key: "notifications", **options)
        lambda do |container|
          logger = options.fetch(:logger) { lookup(container, logger_key) }
          instrumenter = options.fetch(:instrumenter) do
            notifications = lookup(container, notifications_key)
            Instrumenter.new(notifications) if notifications
          end
          db = database(gateway, container, logger: logger)
          Store.new(db: db, **options, logger: logger, instrumenter: instrumenter)
        end
      end

      # @api private
      # @since 0.1.0
      def self.database(gateway, container, logger: nil)
        gateway = container[gateway] if gateway.is_a?(String)
        gateway = gateway.connection if gateway.respond_to?(:connection) && !gateway.is_a?(Sequel::Database)
        if gateway.is_a?(Sequel::Database)
          warn_about_sqlite_locking(gateway, logger: logger)
          return gateway
        end

        raise ConfigurationError,
          "gateway must be a container key, a ROM gateway or a Sequel::Database, got #{gateway.inspect}"
      end

      # @api private
      # @since 0.2.0
      def self.lookup(container, key)
        container[key] if container && key && container.respond_to?(:key?) && container.key?(key)
      end

      # See the README: a SQLite connection waiting for a lock otherwise stalls every thread.
      #
      # @api private
      # @since 0.1.0
      def self.warn_about_sqlite_locking(db, logger: nil)
        return unless db.database_type == :sqlite && db.opts[:after_connect].nil?

        if logger
          Cache::Logging.warn(
            logger,
            "SQLite connection lacks busy_handler_timeout",
            tag: "mankai-cache-sql",
            hint: "add after_connect: ->(conn) { conn.busy_handler_timeout = 5000 } to database options"
          )
        else
          $stderr.write(
            "[mankai-cache-sql] SQLite connection lacks busy_handler_timeout: add " \
            "after_connect: ->(conn) { conn.busy_handler_timeout = 5000 } to the database's " \
            "connection options (see the mankai-cache-sql README).\n"
          )
        end
      end
    end
  end
end
