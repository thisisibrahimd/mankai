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
        factory = lambda do |container|
          logger = options.fetch(:logger) { lookup(container, logger_key) }
          instrumenter = resolve_instrumenter(container, notifications_key, options)
          db = resolve_database(gateway, container)
          Store.new(db: db, **options, logger: logger, instrumenter: instrumenter)
        rescue ArgumentError => exception
          raise ConfigurationError, exception.message
        end
        factory.define_singleton_method(:prepare) { |instrumenter| instrumenter&.register(:"sql.error") }
        factory
      end

      # @api private
      # @since 0.2.0
      def self.resolve_instrumenter(container, notifications_key, options)
        options.fetch(:instrumenter) do
          notifications = lookup(container, notifications_key)
          Instrumenter.new(notifications) if notifications
        end
      end

      # @api private
      # @since 0.1.0
      def self.database(gateway, container, logger: nil)
        resolve_database(gateway, container).tap do |db|
          warn_about_sqlite_locking(db, logger: logger)
        end
      end

      # @api private
      # @since 0.2.0
      # :reek:ManualDispatch
      def self.resolve_database(gateway, container)
        gateway = lookup_gateway(container, gateway) if gateway.is_a?(String)
        gateway = gateway.connection if gateway.respond_to?(:connection) && !gateway.is_a?(Sequel::Database)
        return gateway if gateway.is_a?(Sequel::Database)

        raise ConfigurationError,
          "gateway must be a container key, a ROM gateway or a Sequel::Database, got #{gateway.inspect}"
      end

      # @api private
      # @since 0.2.0
      # :reek:ManualDispatch
      def self.lookup_gateway(container, key)
        label = key.inspect
        unless valid_container_key?(key) && container.respond_to?(:[])
          raise ConfigurationError, "gateway #{label} could not be resolved from the container"
        end
        if container.respond_to?(:key?) && !container.key?(key)
          raise ConfigurationError,
            "gateway #{label} is not registered in the container; configure gateway: or register #{label}"
        end

        container[key]
      rescue KeyError => exception
        raise ConfigurationError, "gateway #{label} is not registered in the container: #{exception.message}"
      end

      # @api private
      # @since 0.2.0
      # :reek:ManualDispatch
      def self.lookup(container, key)
        return unless valid_container_key?(key) && container.respond_to?(:key?) && container.key?(key)

        container[key]
      end

      # @api private
      # @since 0.2.0
      def self.valid_container_key?(key)
        return false unless key.is_a?(String) || key.is_a?(Symbol)

        text = key.to_s
        text.encoding.ascii_compatible? && text.valid_encoding? && !text.include?("\x00") && !text.split(".").empty?
      end

      # See the README: a SQLite connection waiting for a lock otherwise stalls every thread.
      #
      # @api private
      # @since 0.1.0
      def self.warn_about_sqlite_locking(db, logger: nil)
        return unless db.database_type == :sqlite && !db.opts[:after_connect]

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
