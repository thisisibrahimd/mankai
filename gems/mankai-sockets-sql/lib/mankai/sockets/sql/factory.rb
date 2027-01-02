# frozen_string_literal: true

module Mankai
  module Sockets
    module SQL
      # Builds the backend from the provider's context and the options given to SQL.backend.
      #
      # @api private
      # @since 0.1.0
      module Factory
        # Makes SQLite wait for locks without holding Ruby's global lock.
        #
        # @api private
        # @since 0.1.0
        SQLITE_BUSY_HANDLER = ->(connection) { connection.busy_handler_timeout = 5000 }

        module_function

        # @api private
        # @since 0.1.0
        def call(context, **raw_options)
          options = Options.call(raw_options)
          db = resolve_database(options[:gateway], context.container)
          warn_about_database(db, context, context.logger)

          Backend.new(
            db: db,
            table: options[:table],
            clock: context.clock,
            instrumenter: context.instrumenter,
            options: options
          )
        end

        # @api private
        # @since 0.1.0
        def resolve_database(gateway, container)
          gateway = lookup_gateway(gateway, container) if gateway.is_a?(String) && container
          gateway = gateway.connection if gateway.respond_to?(:connection) && !gateway.is_a?(Sequel::Database)
          return gateway if gateway.is_a?(Sequel::Database)

          raise ConfigurationError,
            "gateway must be a container key, a gateway with #connection, or a Sequel::Database, " \
            "got #{gateway.inspect}"
        end

        # @api private
        # @since 0.2.0
        def lookup_gateway(key, container)
          if !key.encoding.ascii_compatible? || !key.valid_encoding? || key.empty? || key.split(".").empty?
            raise ConfigurationError, "gateway container key must be a valid non-empty String, got #{key.inspect}"
          end
          if container.respond_to?(:key?) && !container.key?(key)
            raise ConfigurationError, "gateway #{key.inspect} is not registered in the container"
          end

          container[key]
        rescue KeyError
          raise ConfigurationError, "gateway #{key.inspect} is not registered in the container"
        end

        # A second pool for polling, without the app's loggers. In-memory SQLite cannot share a
        # pool across connections, so it keeps the app's pool.
        #
        # @api private
        # @since 0.1.0
        def quiet_copy(db)
          return db if db.database_type == :sqlite && [nil, "", ":memory:"].include?(db.opts[:database])

          options = db.opts.except(:loggers, :logger, :orig_opts).merge(logger: nil, test: false)
          options[:after_connect] ||= SQLITE_BUSY_HANDLER if db.database_type == :sqlite
          Sequel.connect(options, keep_reference: false)
        end

        # @api private
        # @since 0.1.0
        def warn_about_database(db, context, logger)
          warn_about_pool_size(db, context.executor_threads, logger)
          warn_about_time_precision(db, logger)
          warn_about_sqlite_locking(db, logger)
        end

        # @api private
        # @since 0.1.0
        def warn_about_pool_size(db, executor_threads, logger)
          needed = executor_threads.to_i + 1
          size = db.pool.respond_to?(:max_size) ? db.pool.max_size : nil
          return unless size && size < needed

          Sockets::Logging.warn(
            logger,
            "database pool size is smaller than needed (executor threads + polling); raise max_connections",
            pool_size: size,
            needed: needed
          )
        end

        # @api private
        # @since 0.1.0
        def warn_about_time_precision(db, logger)
          return unless db.database_type == :mysql && !db.supports_timestamp_usecs?

          Sockets::Logging.warn(
            logger,
            "database connection stores times in whole seconds; add fractional_seconds=true to the database URL"
          )
        end

        # @api private
        # @since 0.1.0
        def warn_about_sqlite_locking(db, logger)
          return unless db.database_type == :sqlite && db.opts[:after_connect].nil?

          Sockets::Logging.warn(
            logger,
            "SQLite connections hold Ruby's global lock while waiting for a database lock; " \
            "add after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }"
          )
        end
      end
    end
  end
end
