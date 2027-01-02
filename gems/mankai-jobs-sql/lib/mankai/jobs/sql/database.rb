# frozen_string_literal: true

require "time"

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
        # @since 0.3.0
        TIMESTAMP_COLUMNS = %i[scheduled_at enqueued_at finished_at].freeze
        private_constant :TIMESTAMP_COLUMNS

        # @api private
        # @since 0.3.0
        ROW_TIMESTAMP_COLUMNS = %i[scheduled_at enqueued_at finished_at created_at updated_at].freeze
        private_constant :ROW_TIMESTAMP_COLUMNS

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
          to_utc(clock.call)
        end

        # Normalizes an outbound Ruby timestamp to UTC before writing or comparing in SQL.
        #
        # @param value [Time, DateTime, nil]
        # @return [Time, nil]
        #
        # @api private
        # @since 0.3.0
        def to_utc(value)
          return nil if value.nil?
          return value.getutc if value.is_a?(Time)
          return value.to_time.getutc if value.respond_to?(:to_time)

          value
        end

        # Normalizes a timestamp read from the database to UTC, compensating when Sequel has no
        # database timezone configured (where UTC wall-clock values are stored without an offset
        # and read back tagged with the host's local timezone).
        #
        # @param value [Time, DateTime, String, nil]
        # @return [Time, nil]
        #
        # @api private
        # @since 0.3.0
        def normalize_time(value)
          return nil if value.nil?

          unconfigured = unconfigured_timezone?
          return parse_unconfigured_timestamp(value) if unconfigured && value.is_a?(String)

          time = value.is_a?(String) ? db.to_application_timestamp(value) : value
          return time.to_time.getutc if defined?(::DateTime) && time.is_a?(::DateTime)

          time.is_a?(Time) ? coerce_utc(time, unconfigured) : time
        end

        # Normalizes all timestamp columns on a raw jobs_records row hash to UTC.
        #
        # @param row [Hash]
        # @return [Hash]
        #
        # @api private
        # @since 0.3.0
        def normalize_row(row)
          normalized = row.dup
          ROW_TIMESTAMP_COLUMNS.each do |column|
            normalized[column] = normalize_time(normalized[column]) if normalized.key?(column)
          end
          normalized
        end

        # Builds a Record with timestamps normalized to UTC.
        #
        # @api private
        # @since 0.3.0
        def record(row, claim_id: nil, process_id: nil)
          normalized = row.dup
          TIMESTAMP_COLUMNS.each do |column|
            normalized[column] = normalize_time(normalized[column]) if normalized.key?(column)
          end
          Record.new(normalized, claim_id: claim_id, process_id: process_id)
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
        # @since 0.3.0
        def unconfigured_timezone?
          db.timezone.nil? && !(db.respond_to?(:use_timestamp_timezones?) && db.use_timestamp_timezones?)
        end

        # @api private
        # @since 0.3.0
        def coerce_utc(time, unconfigured)
          return time.getutc unless unconfigured

          wall =
            if time.utc?
              return time unless Sequel.application_timezone == :utc

              time.getlocal
            else
              time
            end
          Time.utc(wall.year, wall.month, wall.day, wall.hour, wall.min, wall.sec + wall.subsec)
        end

        # @api private
        # @since 0.3.0
        def parse_unconfigured_timestamp(value)
          if value.match?(/[Zz]\z|[+-]\d\d:?\d\d\z/)
            Time.parse(value).getutc
          else
            Time.parse("#{value} UTC")
          end
        end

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
