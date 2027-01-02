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

          settings = store_settings(options, context).merge(wakeup: wakeup_for(db, options, context.logger))
          store = Store.new(db: db, **settings)
          process_store_builder = options[:silence_polling] ? -> { Store.new(db: quiet_copy(db), **settings) } : nil

          Backend.new(
            store: store,
            process_store: (store unless options[:silence_polling]),
            process_store_builder: process_store_builder,
            runner: context.runner, builder: context.builder,
            recurring: context.recurring, logger: context.logger, clock: context.clock, options: options,
            wakeup: settings[:wakeup]
          )
        end

        # @api private
        # @since 0.1.0
        def store_settings(options, context)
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
          return db if memory_sqlite?(db)

          copy = Sequel.connect(**quiet_options(db), keep_reference: false)
          copy.timezone = db.timezone || Sequel.database_timezone || :utc
          copy
        end

        # @api private
        # @since 0.2.0
        def quiet_options(db)
          options = db.opts.except(:loggers, :logger, :orig_opts).merge(logger: nil, test: false)
          # This pool is ours, so it can wait for locks the way warn_about_sqlite_locking asks the
          # app to.
          options[:after_connect] ||= SQLITE_BUSY_HANDLER if db.database_type == :sqlite
          options
        end

        # @api private
        # @since 0.2.0
        def memory_sqlite?(db)
          db.database_type == :sqlite && [nil, "", ":memory:"].include?(db.opts[:database])
        end

        # Every backend wakes workers in its own process. Unless `wakeup: :poll`, it also uses the
        # database's way of waking workers in other processes: NOTIFY on PostgreSQL (with the pg
        # driver) and data_version on a SQLite file. MySQL and MariaDB have none.
        #
        # @api private
        # @since 0.2.0
        def wakeup_for(db, options, logger)
          remote = remote_wakeup(db, options, logger) unless options[:wakeup] == :poll
          Wakeup::Mechanism.new(hub: Wakeup::Hub.new, remote: remote)
        end

        # @api private
        # @since 0.2.0
        def remote_wakeup(db, options, logger)
          # Listeners reconnect after every outage, so Sequel must not keep each Database it opens.
          connect = -> { Sequel.connect(**quiet_options(db), max_connections: 1, keep_reference: false) }
          case db.database_type
          when :postgres
            return Wakeup::Notify.new(channel: "#{options[:table_prefix]}ready", connect: connect) if
              db.respond_to?(:listen)

            Jobs::Logging.warn(
              logger,
              "PostgreSQL adapter can't LISTEN; falling back to polling",
              adapter: db.adapter_scheme, hint: "use the pg driver or set wakeup: :poll"
            )
            nil
          when :sqlite
            Wakeup::DataVersion.new(connect: connect) unless memory_sqlite?(db)
          end
        end

        # MySQL and MariaDB keep whole seconds unless Sequel is told to send fractions, so jobs
        # scheduled for "in 0.2 seconds" could run up to a second off.
        #
        # @api private
        # @since 0.1.0
        def warn_about_time_precision(db, logger)
          return unless db.database_type == :mysql && !db.supports_timestamp_usecs?

          Jobs::Logging.warn(
            logger,
            "MySQL/MariaDB connection stores times in whole seconds",
            hint: "add fractional_seconds=true to the database URL before running migrations"
          )
        end

        # Sequel defaults to no database timezone, which writes UTC wall-clock values without an
        # offset and parses them back as local time on non-UTC hosts.
        #
        # @api private
        # @since 0.3.0
        def warn_about_timezone(db, logger)
          return unless db.timezone.nil? && Sequel.database_timezone.nil?

          Jobs::Logging.warn(
            logger,
            "database connection has no timezone configured",
            hint: "set db.timezone = :utc or Sequel.database_timezone = :utc"
          )
        end

        # Settings of the app's connection that mankai-jobs cannot change itself.
        #
        # @api private
        # @since 0.1.0
        def warn_about_database(db, options, logger)
          warn_about_pool_size(db, options, logger)
          warn_about_time_precision(db, logger)
          warn_about_timezone(db, logger)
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

          Jobs::Logging.warn(
            logger,
            "SQLite connection lacks busy_handler_timeout",
            hint: "add after_connect: ->(conn) { conn.busy_handler_timeout = 5000 } to database options"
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

          Jobs::Logging.warn(
            logger,
            "database pool size too small for worker process",
            pool_size: size, needed: needed, hint: "raise max_connections on the database URL"
          )
        end
      end
    end
  end
end
