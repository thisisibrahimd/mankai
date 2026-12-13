# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Builds the SQL backend from the provider's context and the options given to
      # Mankai::Jobs::SQL.backend(...).
      #
      # `gateway:` may be a container key (default "db.gateway"; use "db.gateways.jobs" for a
      # separate database), a ROM gateway, or a Sequel::Database.
      #
      # @api private
      # @since 0.1.0
      module Factory
        # Makes a SQLite connection wait for locks without holding Ruby's global lock, so other
        # threads keep running while it waits. Pass it as the connection's `after_connect`.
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
          warn_about_database(db, options, context.logger)

          store_options = store_options(options, context)
          store = Store.new(db: db, **store_options)
          process_store = options[:silence_polling] ? Store.new(db: quiet_copy(db), **store_options) : store

          Backend.new(
            store: store, process_store: process_store, runner: context.runner, builder: context.builder,
            recurring: context.recurring, logger: context.logger, clock: context.clock, options: options
          )
        end

        # @api private
        # @since 0.1.0
        def store_options(options, context)
          {
            tables: Tables.new(options[:table_prefix]),
            clock: context.clock,
            preserve_finished: options[:preserve_finished],
            in_transaction: options[:in_transaction],
            instrumenter: context.instrumenter,
            # Jobs of a dead process go through their retry rules.
            rescuer: ->(envelope, error) { context.runner.recover(envelope, error) }
          }
        end

        # Backs `hanami jobs install`.
        #
        # @api private
        # @since 0.1.0
        def install(root:, out:, table_prefix: "jobs_")
          Migration.install(root: root, out: out, table_prefix: table_prefix)
        end

        # @api private
        # @since 0.1.0
        def resolve_database(gateway, container)
          gateway = container[gateway] if gateway.is_a?(String) && container
          gateway = gateway.connection if gateway.respond_to?(:connection) && !gateway.is_a?(Sequel::Database)
          return gateway if gateway.is_a?(Sequel::Database)

          raise ConfigurationError,
            "gateway must be a container key, a ROM gateway or a Sequel::Database, got #{gateway.inspect}"
        end

        # A second connection pool to the same database, without the app's loggers and query
        # instrumentation, so the constant polling of worker processes stays out of the logs.
        # Falls back to the app's connection for in-memory SQLite, which cannot be shared.
        #
        # @api private
        # @since 0.1.0
        def quiet_copy(db)
          return db if db.database_type == :sqlite && [nil, "", ":memory:"].include?(db.opts[:database])

          options = db.opts.except(:loggers, :logger, :orig_opts).merge(logger: nil, test: false)
          # This pool is ours, so it can wait for locks the way warn_about_sqlite_locking asks the
          # app to.
          options[:after_connect] ||= SQLITE_BUSY_HANDLER if db.database_type == :sqlite
          Sequel.connect(options)
        end

        # MySQL and MariaDB keep whole seconds unless Sequel is told to send fractions, so jobs
        # scheduled for "in 0.2 seconds" could run up to a second off.
        #
        # @api private
        # @since 0.1.0
        def warn_about_time_precision(db, logger)
          return unless db.database_type == :mysql && !db.supports_timestamp_usecs?

          logger.warn(
            "[mankai-jobs] this MySQL/MariaDB connection stores times in whole seconds. Add " \
            "fractional_seconds=true to the database URL (before running mankai-jobs' migrations)."
          )
        end

        # Settings of the app's connection that mankai-jobs cannot change itself.
        #
        # @api private
        # @since 0.1.0
        def warn_about_database(db, options, logger)
          warn_about_pool_size(db, options, logger)
          warn_about_time_precision(db, logger)
          warn_about_sqlite_locking(db, logger)
        end

        # By default, a SQLite connection waiting for a lock holds Ruby's global lock, so every
        # other thread in the process (other jobs, heartbeats, web requests) stops for up to 5
        # seconds, including the thread holding the lock. The connection belongs to the app, so
        # say how to fix it rather than change it. Any `after_connect` counts as handled.
        #
        # @api private
        # @since 0.1.0
        def warn_about_sqlite_locking(db, logger)
          return unless db.database_type == :sqlite && db.opts[:after_connect].nil?

          logger.warn(
            "[mankai-jobs] SQLite connections hold Ruby's global lock while waiting for a database lock, " \
            "stalling worker threads. Add after_connect: ->(conn) { conn.busy_handler_timeout = 5000 } to the " \
            "database's connection options (see the mankai-jobs-sql README)."
          )
        end

        # Each worker needs one connection per thread, plus polling and heartbeats.
        #
        # @api private
        # @since 0.1.0
        def warn_about_pool_size(db, options, logger)
          needed = options[:workers].map { |worker| worker[:threads] + 2 }.max || 0
          size = db.pool.respond_to?(:max_size) ? db.pool.max_size : nil
          return unless size && size < needed

          logger.warn(
            "[mankai-jobs] database pool size #{size} is smaller than the #{needed} connections a worker " \
            "process needs (threads + 2). Raise max_connections on the database URL."
          )
        end
      end
    end
  end
end
