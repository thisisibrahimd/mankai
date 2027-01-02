# frozen_string_literal: true

require "dry/monads"
require "sequel"
require "time"

module Mankai
  module Workflows
    module SQL
      # Durable SQL store for `mankai-workflows`, sharing `mankai-jobs-sql`'s
      # `transaction_database` for atomic workflow task commits across PostgreSQL, MySQL 8+,
      # MariaDB, and SQLite.
      #
      # Uses 100% Sequel query DSL (zero `Sequel.lit`), conflict-safe open-run inserts that never
      # abort PostgreSQL transactions, `FOR UPDATE` locking on `workflow_open_runs`, and UTC
      # timestamp normalization (`.getutc`).
      #
      # @api public
      # @since 0.1.0
      class Store
        include Dry::Monads[:result]
        include Workflows::Store

        # Sentinel distinguishing omitted optional fields from explicit `nil`.
        #
        # @api private
        # @since 0.1.0
        UNSET = Object.new.freeze

        # Transaction retry options for outermost internal writes on serialization/deadlock errors.
        #
        # @api private
        # @since 0.1.0
        RETRY_OPTIONS = {retry_on: [Sequel::SerializationFailure], num_retries: 5}.freeze
        private_constant :RETRY_OPTIONS

        # @return [Sequel::Database]
        #
        # @api public
        # @since 0.1.0
        attr_reader :db

        # @return [Tables]
        #
        # @api public
        # @since 0.1.0
        attr_reader :tables

        # @param db [Sequel::Database] shared `transaction_database` from `mankai-jobs-sql`
        # @param table_prefix [String] validated SQL table prefix (default `"workflow_"`)
        # @raise [Mankai::Workflows::ConfigurationError]
        #
        # @api public
        # @since 0.1.0
        def initialize(db:, table_prefix: Tables::DEFAULT_PREFIX)
          unless db.is_a?(Sequel::Database)
            raise ConfigurationError, "SQL::Store requires a Sequel::Database, got #{db.inspect}"
          end

          @db = db
          @tables = Tables.new(table_prefix)
          @transaction_options = transaction_options_for(db).freeze
        end

        # Runs `block` in a database transaction, joining an already-open transaction and mapping
        # {Mankai::Workflows::Store::Rollback} to `Sequel::Rollback`.
        #
        # @param retriable [Boolean] retry outermost transaction on `Sequel::SerializationFailure`
        # @return [Object]
        #
        # @api public
        # @since 0.1.0
        def transaction(retriable: false)
          options = @db.in_transaction? ? {} : @transaction_options
          options = options.merge(RETRY_OPTIONS) if retriable && !@db.in_transaction?
          @db.transaction(**options) do
            yield
          rescue Workflows::Store::Rollback
            raise Sequel::Rollback
          end
        end

        # Registers a callback invoked only after the outermost database transaction commits
        # (or immediately when no transaction is active).
        #
        # @return [nil]
        #
        # @api public
        # @since 0.1.0
        def after_commit(&block)
          raise ArgumentError, "after_commit requires a block" unless block

          if @db.in_transaction?
            @db.after_commit(&block)
          else
            yield
          end
          nil
        end

        # Atomically creates a workflow run, enforcing one open run per `workflow_id` without
        # partial unique indexes and without aborting PostgreSQL transactions on conflict.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def create_run(
          workflow_id:,
          run_id:,
          type:,
          queue:,
          input:,
          started_at:,
          execution_deadline: nil,
          id_conflict: :fail,
          id_reuse: :allow
        )
          utc_started = to_utc(started_at)
          utc_deadline = to_utc(execution_deadline)

          transaction(retriable: true) do
            open_row = acquire_open_run_row(workflow_id: workflow_id, run_id: run_id)
            if open_row[:run_id] != run_id
              next resolve_open_conflict(open_row[:run_id], id_conflict)
            end

            reuse_failure = check_id_reuse(workflow_id, id_reuse)
            if reuse_failure
              open_runs_ds.where(workflow_id: workflow_id, run_id: run_id).delete
              next reuse_failure
            end

            persist_new_run(
              workflow_id: workflow_id,
              run_id: run_id,
              type: type,
              queue: queue,
              input: input,
              execution_deadline: utc_deadline,
              started_at: utc_started
            )
          end
        end

        # Acquires a `FOR UPDATE` row lock on `workflow_open_runs` for `workflow_id` and yields
        # the open {RunDescription} (or `nil` if no run is open).
        #
        # @param workflow_id [String]
        # @return [Object]
        #
        # @api public
        # @since 0.1.0
        def with_open_run_lock(workflow_id)
          transaction do
            open_row = open_runs_ds.where(workflow_id: workflow_id).for_update.first
            run = open_row ? find_run(open_row[:run_id]) : nil
            yield run
          end
        end

        # @param run_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_run(run_id)
          row = runs_ds.where(run_id: run_id).first
          row ? build_run_description(row) : nil
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_latest_run(workflow_id)
          row = runs_ds.where(workflow_id: workflow_id).order(Sequel.desc(:run_id)).first
          row ? build_run_description(row) : nil
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_open_run(workflow_id)
          open_row = open_runs_ds.where(workflow_id: workflow_id).first
          open_row ? find_run(open_row[:run_id]) : nil
        end

        # Lists runs newest `run_id` first with optional `type`/`status` filters and cursor `after`.
        #
        # @return [Page]
        #
        # @api public
        # @since 0.1.0
        def list_runs(type: nil, status: nil, limit: 50, after: nil)
          ds = runs_ds
          ds = ds.where(type: type) if type
          ds = ds.where(status: status) if status
          ds = ds.where(Sequel[:run_id] < after) if after

          rows = ds.order(Sequel.desc(:run_id)).limit(limit + 1).all
          has_more = rows.length > limit
          page_rows = has_more ? rows.first(limit) : rows
          items = page_rows.map { |row| build_run_description(row) }
          Page.new(items: items, next_cursor: has_more ? items.last.run_id : nil)
        end

        # @param run_id [String]
        # @return [Array<HistoryEvent>]
        #
        # @api public
        # @since 0.1.0
        def load_events(run_id)
          events_ds.where(run_id: run_id).order(:seq).all.map { |row| build_history_event(row) }
        end

        # Appends consecutive events to `workflow_events` and updates `history_length` on
        # `workflow_runs`.
        #
        # @param run_id [String]
        # @param events [Array<Hash, HistoryEvent>]
        # @return [Array<HistoryEvent>]
        #
        # @api public
        # @since 0.1.0
        def append_events(run_id, events)
          return [] if events.empty?

          transaction(retriable: true) do
            run_row = runs_ds.where(run_id: run_id).for_update.first
            raise Error, "Unknown workflow run #{run_id.inspect}" unless run_row

            appended = build_appended_events(events, run_row[:history_length] + 1)
            insert_events_rows(run_id, appended)
            runs_ds.where(run_id: run_id).update(
              history_length: run_row[:history_length] + appended.length,
              updated_at: to_utc(appended.last.recorded_at) || run_row[:updated_at]
            )
            appended
          end
        end

        # Updates a run's status and outcome fields, releasing `workflow_open_runs` and cancelling
        # pending activities and active timers when transitioning to a closed status.
        #
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def update_run(
          run_id,
          status:,
          updated_at:,
          close_reason: UNSET,
          result: UNSET,
          error: UNSET,
          closed_at: UNSET
        )
          transaction(retriable: true) do
            run = find_run(run_id)
            return nil unless run

            utc_updated = to_utc(updated_at)
            attrs = build_run_update_attrs(
              status: status, close_reason: close_reason, result: result,
              error: error, closed_at: closed_at, updated_at: utc_updated
            )
            runs_ds.where(run_id: run_id).update(attrs)

            if Status.closed?(status)
              open_runs_ds.where(workflow_id: run.workflow_id, run_id: run_id).delete
              cancel_pending_activities(run_id: run_id, closed_at: attrs[:closed_at] || utc_updated)
              cancel_active_timers(run_id: run_id)
            end

            find_run(run_id)
          end
        end

        # Inserts a scheduled activity row at attempt 1.
        #
        # @return [Mankai::Workflows::Store::ActivityRecord]
        #
        # @api public
        # @since 0.1.0
        def create_activity(run_id:, seq:, key:, queue:, retry_policy:, timeouts:, scheduled_at:)
          utc_time = to_utc(scheduled_at)
          row = {
            run_id: run_id,
            seq: seq,
            key: key,
            queue: queue,
            status: "scheduled",
            attempt: 1,
            retry_policy: Values.dump(retry_policy),
            timeouts: Values.dump(timeouts),
            first_scheduled_at: utc_time,
            scheduled_at: utc_time,
            started_at: nil,
            last_error: nil,
            closed_at: nil
          }
          activities_ds.insert(row)
          build_activity_record(row)
        end

        # @return [Mankai::Workflows::Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_activity(run_id:, seq:)
          row = activities_ds.where(run_id: run_id, seq: seq).first
          row ? build_activity_record(row) : nil
        end

        # Fenced conditional update transitioning a matching scheduled activity attempt to running.
        #
        # @return [Mankai::Workflows::Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def claim_activity_attempt(run_id:, seq:, attempt:, started_at:)
          updated = activities_ds
            .where(run_id: run_id, seq: seq, status: "scheduled", attempt: attempt)
            .update(status: "running", started_at: to_utc(started_at))
          return nil unless updated == 1

          find_activity(run_id: run_id, seq: seq)
        end

        # Fenced conditional update completing a matching running activity attempt.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def complete_activity_attempt(run_id:, seq:, attempt:, closed_at:)
          activities_ds
            .where(run_id: run_id, seq: seq, status: "running", attempt: attempt)
            .update(status: "completed", closed_at: to_utc(closed_at)) == 1
        end

        # Fenced conditional update rescheduling a matching activity attempt.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def reschedule_activity_attempt(run_id:, seq:, attempt:, next_attempt:, scheduled_at:, last_error:)
          activities_ds
            .where(run_id: run_id, seq: seq, attempt: attempt, status: %w[scheduled running])
            .update(
              status: "scheduled",
              attempt: next_attempt,
              scheduled_at: to_utc(scheduled_at),
              started_at: nil,
              last_error: last_error.nil? ? nil : Values.dump(last_error)
            ) == 1
        end

        # Fenced conditional update marking a matching activity attempt failed or timed_out.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fail_activity_attempt(run_id:, seq:, attempt:, closed_at:, last_error:, status: "failed")
          activities_ds
            .where(run_id: run_id, seq: seq, attempt: attempt, status: %w[scheduled running])
            .update(
              status: status,
              closed_at: to_utc(closed_at),
              last_error: last_error.nil? ? nil : Values.dump(last_error)
            ) == 1
        end

        # Cancels all unstarted (`"scheduled"`) activities for `run_id`.
        #
        # @return [Array<Integer>]
        #
        # @api public
        # @since 0.1.0
        def cancel_pending_activities(run_id:, closed_at:)
          seqs = activities_ds.where(run_id: run_id, status: "scheduled").select_map(:seq)
          return [] if seqs.empty?

          activities_ds.where(run_id: run_id, seq: seqs, status: "scheduled")
            .update(status: "cancelled", closed_at: to_utc(closed_at))
          seqs
        end

        # @param run_id [String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def open_activities?(run_id)
          !activities_ds.where(run_id: run_id, status: %w[scheduled running]).empty?
        end

        # Inserts a scheduled durable timer row.
        #
        # @return [Mankai::Workflows::Store::TimerRecord]
        #
        # @api public
        # @since 0.1.0
        def create_timer(run_id:, seq:, fire_at:)
          utc_fire = to_utc(fire_at)
          timers_ds.insert(run_id: run_id, seq: seq, fire_at: utc_fire, status: "scheduled")
          Workflows::Store::TimerRecord.new(run_id: run_id.dup.freeze, seq: seq, fire_at: utc_fire, status: "scheduled")
        end

        # @return [Mankai::Workflows::Store::TimerRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_timer(run_id:, seq:)
          row = timers_ds.where(run_id: run_id, seq: seq).first
          return nil unless row

          Workflows::Store::TimerRecord.new(
            run_id: row[:run_id].dup.freeze,
            seq: row[:seq],
            fire_at: from_db_time(row[:fire_at]),
            status: row[:status].dup.freeze
          )
        end

        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fire_timer(run_id:, seq:)
          timers_ds.where(run_id: run_id, seq: seq, status: "scheduled").update(status: "fired") == 1
        end

        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def cancel_timer(run_id:, seq:)
          timers_ds.where(run_id: run_id, seq: seq, status: "scheduled").update(status: "cancelled") == 1
        end

        # Cancels all scheduled timers for `run_id`.
        #
        # @return [Array<Integer>]
        #
        # @api public
        # @since 0.1.0
        def cancel_active_timers(run_id:)
          seqs = timers_ds.where(run_id: run_id, status: "scheduled").select_map(:seq)
          return [] if seqs.empty?

          timers_ds.where(run_id: run_id, seq: seqs, status: "scheduled").update(status: "cancelled")
          seqs
        end

        # Deletes closed runs with `closed_at < before` (oldest `run_id` first) and their events,
        # activities, and timers. Never deletes open runs.
        #
        # @param before [Time]
        # @param batch_size [Integer]
        # @return [Integer]
        #
        # @api public
        # @since 0.1.0
        def delete_expired_closed_runs(before:, batch_size: 100)
          cutoff = to_utc(before)
          transaction(retriable: true) do
            expired_ids = runs_ds
              .where(status: Status::CLOSED)
              .where(Sequel[:closed_at] < cutoff)
              .order(:run_id)
              .limit(batch_size)
              .select_map(:run_id)
            return 0 if expired_ids.empty?

            timers_ds.where(run_id: expired_ids).delete
            activities_ds.where(run_id: expired_ids).delete
            events_ds.where(run_id: expired_ids).delete
            runs_ds.where(run_id: expired_ids).delete
          end
        end

        private

        # @api private
        # @since 0.1.0
        def runs_ds
          @db[@tables[:runs]]
        end

        # @api private
        # @since 0.1.0
        def open_runs_ds
          @db[@tables[:open_runs]]
        end

        # @api private
        # @since 0.1.0
        def events_ds
          @db[@tables[:events]]
        end

        # @api private
        # @since 0.1.0
        def activities_ds
          @db[@tables[:activities]]
        end

        # @api private
        # @since 0.1.0
        def timers_ds
          @db[@tables[:timers]]
        end

        # Conflict-safe insert into `workflow_open_runs` that never aborts the caller's transaction.
        #
        # @api private
        # @since 0.1.0
        def insert_open_run_ignore_conflict(workflow_id:, run_id:)
          row = {workflow_id: workflow_id, run_id: run_id}
          case @db.database_type
          when :mysql
            open_runs_ds.on_duplicate_key_update(workflow_id: Sequel[:workflow_id]).insert(row)
          when :postgres
            open_runs_ds.insert_conflict(target: :workflow_id).insert(row)
          when :sqlite
            open_runs_ds.insert_conflict(:ignore).insert(row)
          else
            begin
              @db.transaction(savepoint: true) { open_runs_ds.insert(row) }
            rescue Sequel::UniqueConstraintViolation
              nil
            end
          end
        end

        # @api private
        # @since 0.1.0
        def resolve_open_conflict(existing_run_id, id_conflict)
          case id_conflict
          when :use_existing
            Success(find_run(existing_run_id))
          when :fail
            Failure[:already_started, existing_run_id]
          else
            raise ArgumentError, "Unknown id_conflict policy #{id_conflict.inspect}"
          end
        end

        # @api private
        # @since 0.1.0
        def check_id_reuse(workflow_id, id_reuse)
          latest = find_latest_run(workflow_id)
          return nil unless latest

          case id_reuse
          when :allow
            nil
          when :reject
            Failure(:id_reuse_rejected)
          when :allow_if_faulted
            latest.status == Status::FAULTED ? nil : Failure(:id_reuse_rejected)
          else
            raise ArgumentError, "Unknown id_reuse policy #{id_reuse.inspect}"
          end
        end

        # @api private
        # @since 0.1.0
        def persist_new_run(workflow_id:, run_id:, type:, queue:, input:, execution_deadline:, started_at:)
          runs_ds.insert(
            run_id: run_id,
            workflow_id: workflow_id,
            type: type,
            status: Status::PENDING,
            queue: queue,
            input: Values.dump(input),
            history_length: 1,
            execution_deadline: execution_deadline,
            started_at: started_at,
            updated_at: started_at
          )
          started_data = {"type" => type, "input" => input, "queue" => queue}
          started_data["execution_deadline"] = execution_deadline.iso8601(6) if execution_deadline
          events_ds.insert(
            run_id: run_id,
            seq: 1,
            type: Engine::Events::WORKFLOW_STARTED,
            data: Values.dump(started_data),
            recorded_at: started_at
          )
          Success(find_run(run_id))
        end

        # @api private
        # @since 0.1.0
        def normalize_event(entry, seq)
          if entry.is_a?(HistoryEvent)
            entry.with(seq: seq)
          else
            type = entry.key?(:type) ? entry[:type] : entry["type"]
            data = entry.key?(:data) ? entry[:data] : entry["data"]
            recorded_at = entry.key?(:recorded_at) ? entry[:recorded_at] : entry["recorded_at"]
            HistoryEvent.new(seq: seq, type: type, data: data || {}, recorded_at: recorded_at)
          end
        end

        # @api private
        # @since 0.1.0
        def insert_events_rows(run_id, events)
          rows = events.map do |evt|
            {
              run_id: run_id,
              seq: evt.seq,
              type: evt.type,
              data: Values.dump(evt.data),
              recorded_at: to_utc(evt.recorded_at) || Time.now.utc
            }
          end
          events_ds.multi_insert(rows)
        end

        # @api private
        # @since 0.1.0
        def build_run_update_attrs(status:, close_reason:, result:, error:, closed_at:, updated_at:)
          attrs = {status: status, updated_at: updated_at}
          attrs[:close_reason] = close_reason unless close_reason.equal?(UNSET)
          attrs[:result] = result.nil? ? nil : Values.dump(result) unless result.equal?(UNSET)
          unless error.equal?(UNSET)
            error_hash = error.is_a?(Problem) ? error.to_h : error
            attrs[:error] = error_hash.nil? ? nil : Values.dump(error_hash)
          end
          attrs[:closed_at] = to_utc(closed_at) unless closed_at.equal?(UNSET)
          attrs
        end

        # @api private
        # @since 0.1.0
        def build_run_description(row)
          RunDescription.new(
            workflow_id: row[:workflow_id],
            run_id: row[:run_id],
            type: row[:type],
            status: row[:status],
            close_reason: row[:close_reason],
            queue: row[:queue],
            input: Values.load(row[:input]),
            result: Values.load(row[:result]),
            error: Problem.from_h(Values.load(row[:error])),
            parent_run_id: row[:parent_run_id],
            continued_from_run_id: row[:continued_from_run_id],
            history_length: row[:history_length],
            execution_deadline: from_db_time(row[:execution_deadline]),
            started_at: from_db_time(row[:started_at]),
            closed_at: from_db_time(row[:closed_at]),
            updated_at: from_db_time(row[:updated_at])
          )
        end

        # @api private
        # @since 0.1.0
        def build_history_event(row)
          HistoryEvent.new(
            seq: row[:seq],
            type: row[:type],
            data: Values.load(row[:data]) || {},
            recorded_at: from_db_time(row[:recorded_at])
          )
        end

        # @api private
        # @since 0.1.0
        def build_appended_events(events, base_seq)
          events.each_with_index.map { |entry, idx| normalize_event(entry, base_seq + idx) }
        end

        # @api private
        # @since 0.1.0
        def build_activity_record(row)
          Workflows::Store::ActivityRecord.new(
            **activity_identity_attrs(row),
            **activity_timing_attrs(row),
            retry_policy: decode_frozen_json(row[:retry_policy]),
            timeouts: decode_frozen_json(row[:timeouts]),
            last_error: decode_frozen_json(row[:last_error])
          )
        end

        # @api private
        # @since 0.1.0
        def activity_identity_attrs(row)
          {
            run_id: row[:run_id].dup.freeze,
            seq: row[:seq],
            key: row[:key].dup.freeze,
            queue: row[:queue].dup.freeze,
            status: row[:status].dup.freeze,
            attempt: row[:attempt]
          }
        end

        # @api private
        # @since 0.1.0
        def activity_timing_attrs(row)
          {
            first_scheduled_at: from_db_time(row[:first_scheduled_at]),
            scheduled_at: from_db_time(row[:scheduled_at]),
            started_at: from_db_time(row[:started_at]),
            closed_at: from_db_time(row[:closed_at])
          }
        end

        # @api private
        # @since 0.1.0
        def decode_frozen_json(value)
          Values.deep_freeze(value.is_a?(String) ? Values.load(value) : value)
        end

        # Normalizes Ruby Time inputs to UTC before sending to Sequel.
        #
        # @api private
        # @since 0.1.0
        def to_utc(value)
          return nil if value.nil?
          return value.getutc if value.is_a?(Time)
          return value.to_time.getutc if value.respond_to?(:to_time)

          Time.iso8601(value.to_s).getutc
        end

        # Loops until `workflow_open_runs` has a locked row for `workflow_id`, avoiding an
        # orphaned run when a concurrent transaction deletes an existing open row between our
        # conflict-ignoring insert and `SELECT ... FOR UPDATE`.
        #
        # @api private
        # @since 0.1.0
        def acquire_open_run_row(workflow_id:, run_id:)
          loop do
            insert_open_run_ignore_conflict(workflow_id: workflow_id, run_id: run_id)
            row = open_runs_ds.where(workflow_id: workflow_id).for_update.first
            return row if row
          end
        end

        # @api private
        # @since 0.1.0
        def transaction_options_for(db)
          case db.database_type
          # SQLite has no row locks: take the write lock up front so concurrent read-then-write
          # transactions serialize instead of failing on lock upgrade with SQLite3::BusyException.
          when :sqlite then {mode: :immediate}
          # Under REPEATABLE READ, InnoDB gap locks can deadlock concurrent FOR UPDATE / inserts.
          when :mysql then {isolation: :committed}
          else {}
          end
        end

        # Normalizes timestamps read back from Sequel into UTC `Time`, matching
        # `Mankai::Jobs::SQL::Database#normalize_time` across all Sequel timezone configurations.
        #
        # @api private
        # @since 0.1.0
        def from_db_time(value)
          return nil if value.nil?

          unconfigured = unconfigured_timezone?
          return parse_unconfigured_timestamp(value) if unconfigured && value.is_a?(String)

          time = value.is_a?(String) ? @db.to_application_timestamp(value) : value
          return time.to_time.getutc if defined?(::DateTime) && time.is_a?(::DateTime)

          time.is_a?(Time) ? coerce_utc(time, unconfigured) : time
        end

        # @api private
        # @since 0.1.0
        def unconfigured_timezone?
          @db.timezone.nil? && !(@db.respond_to?(:use_timestamp_timezones?) && @db.use_timestamp_timezones?)
        end

        # @api private
        # @since 0.1.0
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
        # @since 0.1.0
        def parse_unconfigured_timestamp(value)
          if value.match?(/[Zz]\z|[+-]\d\d:?\d\d\z/)
            Time.parse(value).getutc
          else
            Time.parse("#{value} UTC")
          end
        end
      end
    end
  end
end
