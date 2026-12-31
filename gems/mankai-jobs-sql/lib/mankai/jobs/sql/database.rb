# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # The connection, table names, clock and instrumenter shared by Store and the classes that
      # work beside it (ProcessRegistry, Admin, RecurringTasks), with the transaction rules every
      # write follows.
      #
      # @api private
      # @since 0.1.0
      class Database
        # Deadlocks (common with MySQL/MariaDB gap locks under concurrent inserts) roll back the
        # whole transaction, so it is safe to run it again, after a short random pause.
        #
        # @api private
        # @since 0.1.0
        RETRY = {
          retry_on: [Sequel::SerializationFailure], num_retries: 5,
          before_retry: ->(attempt, _error) { sleep(rand * 0.02 * attempt) }
        }.freeze

        # The events this backend publishes, each "mankai.jobs.sql.<name>". They are registered
        # when the backend is built, so subscribers can find them before they first fire.
        #
        # @api private
        # @since 0.1.0
        EVENTS = %i[
          claim release_claims rescue_claims fail_claims dispatch_scheduled prune_processes enqueue_recurring
          apply_retention output_dropped wakeup_lost wakeup_restored
        ].map { |name| :"sql.#{name}" }.freeze

        # @api private
        # @since 0.1.0
        attr_reader :db, :tables, :clock, :instrumenter

        # @api private
        # @since 0.1.0
        def initialize(db:, tables:, clock:, instrumenter:)
          @db = db
          @tables = tables
          @clock = clock
          @instrumenter = instrumenter.register(*EVENTS)
          @transaction_options = transaction_options_for(db)
        end

        # @api private
        # @since 0.1.0
        def table(name)
          db[tables[name]]
        end

        # @api private
        # @since 0.1.0
        def now
          clock.call
        end

        # Retried after a deadlock or serialization failure (the database rolled it back), unless
        # it is nested in a transaction of the caller's, which only the caller can retry. Pass
        # `retriable: false` for blocks with effects outside the database.
        #
        # @api private
        # @since 0.1.0
        def transaction(retriable: true, &)
          options = @transaction_options
          options = options.merge(RETRY) if retriable && !db.in_transaction?
          db.transaction(**options, &)
        end

        # Locks the rows of `dataset`, skipping rows other transactions hold where supported.
        #
        # @api private
        # @since 0.1.0
        def skip_locked(dataset)
          dataset = dataset.for_update
          dataset.supports_skip_locked? ? dataset.skip_locked : dataset
        end

        # Instruments "mankai.jobs.sql.<name>".
        #
        # @api private
        # @since 0.1.0
        def event(name, **payload)
          instrumenter.instrument(:"sql.#{name}", **payload)
        end

        private

        # @api private
        # @since 0.1.0
        def transaction_options_for(db)
          case db.database_type
          # SQLite has no row locks: take the write lock up front so concurrent claims serialize
          # instead of failing on lock upgrade.
          when :sqlite then {mode: :immediate}
          # Under REPEATABLE READ, InnoDB gap locks can deadlock enqueues against claims.
          when :mysql then {isolation: :committed}
          else {}
          end
        end
      end
    end
  end
end
