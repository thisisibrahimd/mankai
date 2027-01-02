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
      # Uses 100% Sequel query DSL (zero `Sequel.lit`), conflict-safe open-run and update inserts
      # that never abort PostgreSQL transactions, `FOR UPDATE` locking on `workflow_open_runs`,
      # optional payload {Codec} encoding at rest, and UTC timestamp normalization (`.getutc`).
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

        # Mapping of declared search attribute types to typed columns on `workflow_search`.
        #
        # @api private
        # @since 0.1.0
        SEARCH_COLUMNS = {
          string: :string_value,
          integer: :integer_value,
          time: :time_value,
          boolean: :boolean_value
        }.freeze
        private_constant :SEARCH_COLUMNS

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
        # @param codec [#encode, #decode, nil] optional stateless payload codec
        # @raise [Mankai::Workflows::ConfigurationError]
        #
        # @api public
        # @since 0.1.0
        def initialize(db:, table_prefix: Tables::DEFAULT_PREFIX, codec: nil)
          unless db.is_a?(Sequel::Database)
            raise ConfigurationError, "SQL::Store requires a Sequel::Database, got #{db.inspect}"
          end

          @db = db
          @tables = Tables.new(table_prefix)
          @codec = Codec.validate!(codec)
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
          id_reuse: :allow,
          memo: nil,
          search_attributes: nil,
          parent_run_id: nil,
          parent_workflow_id: nil,
          parent_seq: nil,
          parent_close_policy: nil,
          child_depth: 0,
          continuation_count: 0,
          continued_from_run_id: nil,
          metadata: nil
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
              memo: memo,
              search_attributes: search_attributes,
              parent_run_id: parent_run_id,
              parent_workflow_id: parent_workflow_id,
              parent_seq: parent_seq,
              parent_close_policy: parent_close_policy,
              child_depth: child_depth,
              continuation_count: continuation_count,
              continued_from_run_id: continued_from_run_id,
              metadata: metadata,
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
          row ? build_run_description(row, load_search_attributes(run_id: run_id)) : nil
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_latest_run(workflow_id)
          row = runs_ds.where(workflow_id: workflow_id).order(Sequel.desc(:run_id)).first
          row ? build_run_description(row, load_search_attributes(run_id: row[:run_id])) : nil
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

        # Returns open child runs whose `parent_run_id` matches the given run id.
        #
        # @param parent_run_id [String]
        # @return [Array<RunDescription>]
        #
        # @api public
        # @since 0.1.0
        def find_open_children(parent_run_id:)
          rows = runs_ds.where(parent_run_id: parent_run_id, status: Status::OPEN).all
          search_map = load_search_attributes_batch(rows.map { |r| r[:run_id] })
          rows.map { |row| build_run_description(row, search_map[row[:run_id]] || {}) }
        end

        # Lists runs newest `run_id` first with optional `type`, `status`, declared search
        # attribute `filters` (100% Sequel DSL, zero `Sequel.lit`), and cursor `after`.
        #
        # @return [Page]
        #
        # @api public
        # @since 0.1.0
        def list_runs(type: nil, status: nil, filters: nil, limit: 50, after: nil)
          ds = filtered_runs_dataset(type: type, status: status, filters: filters, after: after)
          rows = ds.order(Sequel.desc(Sequel[@tables[:runs]][:run_id])).limit(limit + 1).all
          has_more = rows.length > limit
          page_rows = has_more ? rows.first(limit) : rows
          search_map = load_search_attributes_batch(page_rows.map { |r| r[:run_id] })
          items = page_rows.map { |row| build_run_description(row, search_map[row[:run_id]] || {}) }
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
              updated_at: to_utc(appended.last.recorded_at) || to_utc(from_db_time(run_row[:updated_at]))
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
              closed_ts = attrs[:closed_at] || utc_updated
              open_runs_ds.where(workflow_id: run.workflow_id, run_id: run_id).delete
              cancel_pending_activities(run_id: run_id, closed_at: closed_ts)
              cancel_active_timers(run_id: run_id)
              fail_accepted_updates(run_id: run_id, closed_at: closed_ts)
            end

            find_run(run_id)
          end
        end

        # Atomically closes `old_run_id` as `continued_as_new`, creates `new_run_id` with carried
        # signals, and repoints `workflow_open_runs.run_id` in one transaction.
        #
        # @return [RunDescription]
        #
        # @api public
        # @since 0.1.0
        def continue_run_as_new(
          old_run_id:,
          workflow_id:,
          new_run_id:,
          type:,
          queue:,
          input:,
          started_at:,
          execution_deadline: nil,
          memo: nil,
          search_attributes: nil,
          parent_run_id: nil,
          parent_workflow_id: nil,
          parent_seq: nil,
          parent_close_policy: nil,
          child_depth: 0,
          continuation_count: 1,
          metadata: nil,
          carried_events: [],
          close_event: nil
        )
          utc_started = to_utc(started_at)
          utc_deadline = to_utc(execution_deadline)

          transaction(retriable: true) do
            close_continued_run(old_run_id: old_run_id, close_event: close_event, utc_started: utc_started)
            carried_list = build_appended_events(carried_events, 2)
            insert_continued_run_and_events(
              old_run_id: old_run_id, workflow_id: workflow_id, new_run_id: new_run_id, type: type,
              queue: queue, input: input, memo: memo, parent_run_id: parent_run_id,
              parent_workflow_id: parent_workflow_id, parent_seq: parent_seq,
              parent_close_policy: parent_close_policy, child_depth: child_depth,
              continuation_count: continuation_count, metadata: metadata,
              carried_list: carried_list, utc_started: utc_started, utc_deadline: utc_deadline
            )
            open_runs_ds.where(workflow_id: workflow_id).update(run_id: new_run_id, suspended: false)
            sync_continued_search_attributes(
              old_run_id: old_run_id, new_run_id: new_run_id, search_attributes: search_attributes
            )
            find_run(new_run_id)
          end
        end

        # Sets or clears the suspended flag on `workflow_open_runs` and updates `workflow_runs.status`.
        #
        # @param workflow_id [String]
        # @param suspended [Boolean]
        # @param status [String]
        # @param updated_at [Time]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def set_suspended(workflow_id:, suspended:, status:, updated_at:)
          transaction(retriable: true) do
            open_row = open_runs_ds.where(workflow_id: workflow_id).for_update.first
            return nil unless open_row

            open_runs_ds.where(workflow_id: workflow_id).update(suspended: suspended ? true : false)
            runs_ds.where(run_id: open_row[:run_id]).update(status: status, updated_at: to_utc(updated_at))
            find_run(open_row[:run_id])
          end
        end

        # @param workflow_id [String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def suspended?(workflow_id:)
          row = open_runs_ds.where(workflow_id: workflow_id).first
          row ? row[:suspended] == true : false
        end

        # Creates a durable scheduled activity row.
        #
        # @return [Workflows::Store::ActivityRecord]
        #
        # @api public
        # @since 0.1.0
        def create_activity(run_id:, seq:, key:, queue:, retry_policy:, timeouts:, scheduled_at:)
          utc_scheduled = to_utc(scheduled_at)
          transaction(retriable: true) do
            activities_ds.insert(
              run_id: run_id,
              seq: seq,
              key: key,
              queue: queue,
              status: "scheduled",
              attempt: 1,
              retry_policy: Values.dump(retry_policy),
              timeouts: Values.dump(timeouts),
              first_scheduled_at: utc_scheduled,
              scheduled_at: utc_scheduled,
              cancel_requested: false
            )
            find_activity(run_id: run_id, seq: seq)
          end
        end

        # @param run_id [String]
        # @param seq [Integer]
        # @return [Workflows::Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_activity(run_id:, seq:)
          row = activities_ds.where(run_id: run_id, seq: seq).first
          row ? build_activity_record(row) : nil
        end

        # Finds an activity and its owning run by the unique SHA-256 completion `token_digest`.
        #
        # @param token_digest [String]
        # @return [Array(RunDescription, Workflows::Store::ActivityRecord), nil]
        #
        # @api public
        # @since 0.1.0
        def find_activity_by_token_digest(token_digest:)
          row = activities_ds.where(token_digest: token_digest).first
          return nil unless row

          run = find_run(row[:run_id])
          return nil unless run

          [run, build_activity_record(row)]
        end

        # Atomically claims a scheduled attempt (`WHERE status = 'scheduled' AND attempt = ?`).
        #
        # @return [Workflows::Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def claim_activity_attempt(run_id:, seq:, attempt:, started_at:)
          transaction(retriable: true) do
            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: "scheduled")
              .update(status: "running", started_at: to_utc(started_at))
            updated == 1 ? find_activity(run_id: run_id, seq: seq) : nil
          end
        end

        # Transitions a queued (`scheduled`) activity attempt to `held` while its run is suspended.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def hold_activity_attempt(run_id:, seq:, attempt:)
          transaction(retriable: true) do
            return false unless open_runs_ds.where(run_id: run_id, suspended: true).for_update.first

            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: "scheduled")
              .update(status: "held")
            updated == 1
          end
        end

        # Transitions all `held` activities for `run_id` back to `scheduled` on resume.
        #
        # @param run_id [String]
        # @return [Array<Workflows::Store::ActivityRecord>]
        #
        # @api public
        # @since 0.1.0
        def release_held_activities(run_id:)
          transaction(retriable: true) do
            rows = activities_ds.where(run_id: run_id, status: "held").all
            return [] if rows.empty?

            seqs = rows.map { |row| row[:seq] }
            activities_ds.where(run_id: run_id, seq: seqs, status: "held").update(status: "scheduled")
            activities_ds.where(run_id: run_id, seq: seqs).all.map { |row| build_activity_record(row) }
          end
        end

        # Persists a unique SHA-256 completion `token_digest` on an active `running` attempt.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def set_activity_completion_token(run_id:, seq:, attempt:, token_digest:)
          transaction(retriable: true) do
            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: "running", token_digest: nil)
              .update(token_digest: token_digest)
            updated == 1
          end
        end

        # Records an activity heartbeat timestamp and optional encoded details, returning whether
        # the attempt is still running and whether cancellation was requested.
        #
        # @return [Hash{Symbol => Boolean}]
        #
        # @api public
        # @since 0.1.0
        def record_activity_heartbeat(run_id:, seq:, attempt:, heartbeat_at:, details: UNSET)
          attrs = {heartbeat_at: to_utc(heartbeat_at)}
          attrs[:heartbeat_details] = encode_json(details) unless details.equal?(UNSET)

          transaction(retriable: true) do
            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: "running")
              .update(attrs)
            return {ok: false, cancel_requested: false} unless updated == 1

            row = activities_ds.where(run_id: run_id, seq: seq).first
            {ok: true, cancel_requested: row ? row[:cancel_requested] == true : false}
          end
        end

        # Atomically marks a running attempt `completed`, clearing any completion token digest.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def complete_activity_attempt(run_id:, seq:, attempt:, closed_at:)
          transaction(retriable: true) do
            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: "running")
              .update(status: "completed", closed_at: to_utc(closed_at), token_digest: nil)
            updated == 1
          end
        end

        # Atomically advances an activity row to `next_attempt` (`scheduled`), preserving
        # `heartbeat_details` for resume while clearing `token_digest` and `cancel_requested`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def reschedule_activity_attempt(run_id:, seq:, attempt:, next_attempt:, scheduled_at:, last_error:)
          transaction(retriable: true) do
            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: %w[scheduled running])
              .update(
                status: "scheduled",
                attempt: next_attempt,
                scheduled_at: to_utc(scheduled_at),
                started_at: nil,
                heartbeat_at: nil,
                token_digest: nil,
                cancel_requested: false,
                last_error: encode_json(last_error)
              )
            updated == 1
          end
        end

        # Atomically marks an activity row terminally `failed` or `timed_out`, clearing any token.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fail_activity_attempt(run_id:, seq:, attempt:, status:, closed_at:, last_error:)
          transaction(retriable: true) do
            updated = activities_ds
              .where(run_id: run_id, seq: seq, attempt: attempt, status: %w[scheduled running held])
              .update(
                status: status,
                closed_at: to_utc(closed_at),
                token_digest: nil,
                last_error: encode_json(last_error)
              )
            updated == 1
          end
        end

        # Marks all unstarted (`scheduled`/`held`) activities for `run_id` as `cancelled`, flags
        # `running` activities with `cancel_requested = true`, and clears tokens.
        #
        # @param run_id [String]
        # @param closed_at [Time]
        # @return [Array<Integer>]
        #
        # @api public
        # @since 0.1.0
        def cancel_pending_activities(run_id:, closed_at:)
          transaction(retriable: true) do
            seqs = activities_ds.where(run_id: run_id, status: %w[scheduled held]).select_map(:seq)
            unless seqs.empty?
              activities_ds
                .where(run_id: run_id, seq: seqs, status: %w[scheduled held])
                .update(status: "cancelled", closed_at: to_utc(closed_at), token_digest: nil)
            end
            activities_ds
              .where(run_id: run_id, status: "running")
              .update(cancel_requested: true, token_digest: nil)
            seqs
          end
        end

        # Cancels a specific activity by `(run_id, seq)`: cancels `scheduled`/`held` immediately,
        # or sets `cancel_requested = true` on a `running` activity.
        #
        # @param run_id [String]
        # @param seq [Integer]
        # @param closed_at [Time]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def cancel_activity_attempt(run_id:, seq:, closed_at:)
          transaction(retriable: true) do
            cancelled = activities_ds
              .where(run_id: run_id, seq: seq, status: %w[scheduled held])
              .update(status: "cancelled", closed_at: to_utc(closed_at), token_digest: nil)
            return true if cancelled == 1

            flagged = activities_ds
              .where(run_id: run_id, seq: seq, status: "running")
              .update(cancel_requested: true)
            flagged == 1
          end
        end

        # @param run_id [String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def open_activities?(run_id)
          !activities_ds.where(run_id: run_id, status: %w[scheduled running held]).empty?
        end

        # Creates a durable scheduled timer row.
        #
        # @return [Workflows::Store::TimerRecord]
        #
        # @api public
        # @since 0.1.0
        def create_timer(run_id:, seq:, fire_at:)
          utc_fire = to_utc(fire_at)
          transaction(retriable: true) do
            timers_ds.insert(run_id: run_id, seq: seq, fire_at: utc_fire, status: "scheduled")
            find_timer(run_id: run_id, seq: seq)
          end
        end

        # @param run_id [String]
        # @param seq [Integer]
        # @return [Workflows::Store::TimerRecord, nil]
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

        # Atomically transitions a timer from `scheduled` to `fired`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fire_timer(run_id:, seq:)
          transaction(retriable: true) do
            timers_ds.where(run_id: run_id, seq: seq, status: "scheduled").update(status: "fired") == 1
          end
        end

        # Atomically transitions a timer from `scheduled` to `cancelled`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def cancel_timer(run_id:, seq:)
          transaction(retriable: true) do
            timers_ds.where(run_id: run_id, seq: seq, status: "scheduled").update(status: "cancelled") == 1
          end
        end

        # Cancels all `scheduled` timers for `run_id`.
        #
        # @param run_id [String]
        # @return [Array<Integer>]
        #
        # @api public
        # @since 0.1.0
        def cancel_active_timers(run_id:)
          transaction(retriable: true) do
            seqs = timers_ds.where(run_id: run_id, status: "scheduled").select_map(:seq)
            return [] if seqs.empty?

            timers_ds.where(run_id: run_id, seq: seqs, status: "scheduled").update(status: "cancelled")
            seqs
          end
        end

        # Idempotently inserts or fetches a workflow update row without aborting PostgreSQL
        # transactions on conflict.
        #
        # @return [Array(Symbol, Workflows::Store::UpdateRecord)] `:created`, `:existing`, or `:conflict`
        #
        # @api public
        # @since 0.1.0
        def create_or_find_update(run_id:, update_id:, name:, request_digest:, data:, created_at:)
          utc_now = to_utc(created_at)
          encoded_data = encode_json(data)
          transaction(retriable: true) do
            existing = updates_ds.where(run_id: run_id, update_id: update_id).first
            next existing_update_outcome(existing, request_digest) if existing

            inserted = insert_update_with_savepoint(
              run_id: run_id,
              update_id: update_id,
              name: name,
              status: "accepted",
              request_digest: request_digest,
              data: encoded_data,
              reply: nil,
              created_at: utc_now,
              updated_at: utc_now
            )
            row = updates_ds.where(run_id: run_id, update_id: update_id).first
            next [:created, build_update_record(row)] if inserted

            existing_update_outcome(row, request_digest)
          end
        end

        # Finds a workflow update by `update_id` (optionally scoped to `run_id`).
        #
        # @param update_id [String]
        # @param run_id [String, nil]
        # @return [Workflows::Store::UpdateRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_update(update_id:, run_id: nil)
          ds = updates_ds.where(update_id: update_id)
          ds = ds.where(run_id: run_id) if run_id
          row = ds.first
          row ? build_update_record(row) : nil
        end

        # Records the final outcome (`completed`/`faulted`/`rejected`) and reply for an update.
        #
        # @return [Workflows::Store::UpdateRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def complete_update(run_id:, update_id:, status:, reply:, updated_at:)
          transaction(retriable: true) do
            updated = updates_ds.where(run_id: run_id, update_id: update_id).update(
              status: status,
              reply: encode_json(reply),
              updated_at: to_utc(updated_at)
            )
            updated == 1 ? find_update(update_id: update_id, run_id: run_id) : nil
          end
        end

        # Upserts plaintext typed search attributes on `workflow_search`.
        #
        # @param run_id [String]
        # @param attributes [Hash{String => Hash}]
        # @return [Hash{String => Object}]
        #
        # @api public
        # @since 0.1.0
        def upsert_search_attributes(run_id:, attributes:)
          transaction(retriable: true) do
            attributes.each do |name, entry|
              upsert_single_search_attribute(run_id: run_id, name: name, type: entry["type"], value: entry["value"])
            end
            load_search_attributes(run_id: run_id)
          end
        end

        # Loads all search attributes for `run_id` with UTC normalization on `:time` values.
        #
        # @param run_id [String]
        # @return [Hash{String => Object}]
        #
        # @api public
        # @since 0.1.0
        def load_search_attributes(run_id:)
          rows = search_ds.where(run_id: run_id).all
          extract_search_hash(rows)
        end

        # Deletes closed runs older than `before` in bounded batches, cleaning child tables first.
        #
        # @param before [Time]
        # @param batch_size [Integer]
        # @return [Integer]
        #
        # @api public
        # @since 0.1.0
        def delete_expired_closed_runs(before:, batch_size: 100)
          utc_cutoff = to_utc(before)
          transaction(retriable: true) do
            ids = runs_ds
              .where(status: Status::CLOSED)
              .where(Sequel[:closed_at] < utc_cutoff)
              .limit(batch_size)
              .select_map(:run_id)
            return 0 if ids.empty?

            delete_run_records_batch(ids)
            ids.length
          end
        end

        private

        # @api private
        # @since 0.1.0
        def runs_ds = @db[@tables[:runs]]

        # @api private
        # @since 0.1.0
        def open_runs_ds = @db[@tables[:open_runs]]

        # @api private
        # @since 0.1.0
        def events_ds = @db[@tables[:events]]

        # @api private
        # @since 0.1.0
        def activities_ds = @db[@tables[:activities]]

        # @api private
        # @since 0.1.0
        def timers_ds = @db[@tables[:timers]]

        # @api private
        # @since 0.1.0
        def updates_ds = @db[@tables[:updates]]

        # @api private
        # @since 0.1.0
        def search_ds = @db[@tables[:search]]

        # @api private
        # @since 0.1.0
        def encode_json(value)
          return nil if value.nil?

          Codec.encode(@codec, Values.dump(value))
        end

        # @api private
        # @since 0.1.0
        def decode_json(raw)
          return nil if raw.nil?

          Values.load(Codec.decode(@codec, raw))
        end

        # @api private
        # @since 0.1.0
        def insert_open_run_ignore_conflict(workflow_id:, run_id:)
          row = {workflow_id: workflow_id, run_id: run_id, suspended: false}
          case @db.database_type
          when :postgres, :sqlite
            open_runs_ds.insert_conflict.insert(row)
          when :mysql
            open_runs_ds.insert_ignore.insert(row)
          else
            open_runs_ds.insert_ignore.insert(row)
          end
        end

        # @api private
        # @since 0.1.0
        def insert_update_with_savepoint(row)
          @db.transaction(savepoint: true) do
            updates_ds.insert(row)
            true
          end
        rescue Sequel::UniqueConstraintViolation
          false
        end

        # @api private
        # @since 0.1.0
        def existing_update_outcome(row, request_digest)
          outcome = row[:request_digest] == request_digest ? :existing : :conflict
          [outcome, build_update_record(row)]
        end

        # @api private
        # @since 0.1.0
        def fail_accepted_updates(run_id:, closed_at:)
          updates_ds.where(run_id: run_id, status: "accepted").update(
            status: "faulted",
            reply: encode_json(Problem.runtime(detail: "Workflow closed before update completed").to_h),
            updated_at: closed_at
          )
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
        def persist_new_run(
          workflow_id:,
          run_id:,
          type:,
          queue:,
          input:,
          memo:,
          search_attributes:,
          parent_run_id:,
          parent_workflow_id:,
          parent_seq:,
          parent_close_policy:,
          child_depth:,
          continuation_count:,
          continued_from_run_id:,
          metadata:,
          execution_deadline:,
          started_at:
        )
          runs_ds.insert(
            run_id: run_id,
            workflow_id: workflow_id,
            type: type,
            status: Status::PENDING,
            queue: queue,
            input: encode_json(input),
            memo: encode_json(memo),
            parent_run_id: parent_run_id,
            parent_workflow_id: parent_workflow_id,
            parent_seq: parent_seq,
            parent_close_policy: parent_close_policy,
            child_depth: child_depth,
            continued_from_run_id: continued_from_run_id,
            continuation_count: continuation_count,
            history_length: 1,
            execution_deadline: execution_deadline,
            started_at: started_at,
            updated_at: started_at
          )
          started_data = build_started_event_data(
            type: type, input: input, queue: queue, execution_deadline: execution_deadline, metadata: metadata
          )
          events_ds.insert(
            run_id: run_id,
            seq: 1,
            type: Engine::Events::WORKFLOW_STARTED,
            data: encode_json(started_data),
            recorded_at: started_at
          )
          if search_attributes && !search_attributes.empty?
            upsert_search_attributes(run_id: run_id,
              attributes: search_attributes)
          end
          Success(find_run(run_id))
        end

        # @api private
        # @since 0.1.0
        def build_started_event_data(type:, input:, queue:, execution_deadline:, metadata:)
          data = {"type" => type, "input" => input, "queue" => queue}
          data["execution_deadline"] = execution_deadline.iso8601(6) if execution_deadline
          data["metadata"] = metadata if metadata && !metadata.empty?
          data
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
              data: encode_json(evt.data),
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
          attrs[:result] = result.nil? ? nil : encode_json(result) unless result.equal?(UNSET)
          unless error.equal?(UNSET)
            error_hash = error.is_a?(Problem) ? error.to_h : error
            attrs[:error] = error_hash.nil? ? nil : encode_json(error_hash)
          end
          attrs[:closed_at] = to_utc(closed_at) unless closed_at.equal?(UNSET)
          attrs
        end

        # @api private
        # @since 0.1.0
        def filtered_runs_dataset(type:, status:, filters:, after:)
          ds = runs_ds
          ds = ds.where(type: type) if type
          ds = ds.where(status: status) if status
          ds = ds.where(Sequel[@tables[:runs]][:run_id] < after) if after
          filters && !filters.empty? ? apply_search_filters(ds, filters) : ds
        end

        # @api private
        # @since 0.1.0
        def close_continued_run(old_run_id:, close_event:, utc_started:)
          append_events(old_run_id, [close_event]) if close_event
          runs_ds.where(run_id: old_run_id).update(
            status: Status::COMPLETED,
            close_reason: "continued_as_new",
            closed_at: utc_started,
            updated_at: utc_started
          )
          cancel_pending_activities(run_id: old_run_id, closed_at: utc_started)
          cancel_active_timers(run_id: old_run_id)
          fail_accepted_updates(run_id: old_run_id, closed_at: utc_started)
        end

        # @api private
        # @since 0.1.0
        def insert_continued_run_and_events(
          old_run_id:, workflow_id:, new_run_id:, type:, queue:, input:, memo:,
          parent_run_id:, parent_workflow_id:, parent_seq:, parent_close_policy:,
          child_depth:, continuation_count:, metadata:, carried_list:, utc_started:, utc_deadline:
        )
          runs_ds.insert(
            run_id: new_run_id, workflow_id: workflow_id, type: type, status: Status::PENDING,
            queue: queue, input: encode_json(input), memo: encode_json(memo),
            parent_run_id: parent_run_id, parent_workflow_id: parent_workflow_id,
            parent_seq: parent_seq, parent_close_policy: parent_close_policy,
            child_depth: child_depth, continued_from_run_id: old_run_id,
            continuation_count: continuation_count, history_length: 1 + carried_list.length,
            execution_deadline: utc_deadline, started_at: utc_started, updated_at: utc_started
          )
          started_data = build_started_event_data(
            type: type, input: input, queue: queue, execution_deadline: utc_deadline, metadata: metadata
          )
          events_ds.insert(
            run_id: new_run_id, seq: 1, type: Engine::Events::WORKFLOW_STARTED,
            data: encode_json(started_data), recorded_at: utc_started
          )
          insert_events_rows(new_run_id, carried_list) unless carried_list.empty?
        end

        # @api private
        # @since 0.1.0
        def sync_continued_search_attributes(old_run_id:, new_run_id:, search_attributes:)
          if search_attributes
            upsert_search_attributes(run_id: new_run_id, attributes: search_attributes)
          else
            copy_search_attributes(from_run_id: old_run_id, to_run_id: new_run_id)
          end
        end

        # @api private
        # @since 0.1.0
        def delete_run_records_batch(ids)
          [search_ds, updates_ds, timers_ds, activities_ds, events_ds, runs_ds].each do |ds|
            ds.where(run_id: ids).delete
          end
        end

        # @api private
        # @since 0.1.0
        def build_run_description(row, search = {})
          RunDescription.new(
            **run_identity_attrs(row),
            **run_payload_attrs(row, search),
            **run_lineage_and_timing_attrs(row)
          )
        end

        # @api private
        # @since 0.1.0
        def run_identity_attrs(row)
          {
            workflow_id: row[:workflow_id],
            run_id: row[:run_id],
            type: row[:type],
            status: row[:status],
            close_reason: row[:close_reason],
            queue: row[:queue]
          }
        end

        # @api private
        # @since 0.1.0
        def run_payload_attrs(row, search)
          {
            input: decode_json(row[:input]),
            result: decode_json(row[:result]),
            error: Problem.from_h(decode_json(row[:error])),
            memo: decode_json(row[:memo]),
            search_attributes: search
          }
        end

        # @api private
        # @since 0.1.0
        def run_lineage_and_timing_attrs(row)
          {
            parent_run_id: row[:parent_run_id],
            parent_workflow_id: row[:parent_workflow_id],
            parent_seq: row[:parent_seq],
            parent_close_policy: row[:parent_close_policy],
            child_depth: row[:child_depth] || 0,
            continued_from_run_id: row[:continued_from_run_id],
            continuation_count: row[:continuation_count] || 0,
            history_length: row[:history_length],
            execution_deadline: from_db_time(row[:execution_deadline]),
            started_at: from_db_time(row[:started_at]),
            closed_at: from_db_time(row[:closed_at]),
            updated_at: from_db_time(row[:updated_at])
          }
        end

        # @api private
        # @since 0.1.0
        def build_history_event(row)
          HistoryEvent.new(
            seq: row[:seq],
            type: row[:type],
            data: decode_json(row[:data]) || {},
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
            retry_policy: decode_frozen_plain_json(row[:retry_policy]),
            timeouts: decode_frozen_plain_json(row[:timeouts]),
            last_error: Values.deep_freeze(decode_json(row[:last_error])),
            token_digest: row[:token_digest]&.dup&.freeze,
            heartbeat_at: from_db_time(row[:heartbeat_at]),
            heartbeat_details: Values.deep_freeze(decode_json(row[:heartbeat_details])),
            cancel_requested: row[:cancel_requested] == true
          )
        end

        # @api private
        # @since 0.1.0
        def build_update_record(row)
          Workflows::Store::UpdateRecord.new(
            **update_identity_attrs(row),
            data: Values.deep_freeze(decode_json(row[:data])),
            reply: Values.deep_freeze(decode_json(row[:reply])),
            created_at: from_db_time(row[:created_at]),
            updated_at: from_db_time(row[:updated_at])
          )
        end

        # @api private
        # @since 0.1.0
        def update_identity_attrs(row)
          {
            run_id: row[:run_id].dup.freeze,
            update_id: row[:update_id].dup.freeze,
            name: row[:name].dup.freeze,
            status: row[:status].dup.freeze,
            request_digest: row[:request_digest].dup.freeze
          }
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
        def decode_frozen_plain_json(value)
          Values.deep_freeze(value.is_a?(String) ? Values.load(value) : value)
        end

        # @api private
        # @since 0.1.0
        def upsert_single_search_attribute(run_id:, name:, type:, value:)
          if value.nil?
            search_ds.where(run_id: run_id, name: name).delete
            return
          end

          col = SEARCH_COLUMNS.fetch(type.to_sym)
          stored_value = type.to_sym == :time ? to_utc(value) : value
          row_attrs = {
            attr_type: type.to_s,
            string_value: nil,
            integer_value: nil,
            time_value: nil,
            boolean_value: nil,
            col => stored_value
          }
          updated = search_ds.where(run_id: run_id, name: name).update(row_attrs)
          search_ds.insert(row_attrs.merge(run_id: run_id, name: name)) if updated.zero?
        end

        # @api private
        # @since 0.1.0
        def copy_search_attributes(from_run_id:, to_run_id:)
          rows = search_ds.where(run_id: from_run_id).all
          return if rows.empty?

          copies = rows.map do |row|
            copied = row.merge(run_id: to_run_id)
            copied[:time_value] = to_utc(from_db_time(row[:time_value])) unless row[:time_value].nil?
            copied
          end
          search_ds.multi_insert(copies)
        end

        # @api private
        # @since 0.1.0
        def load_search_attributes_batch(run_ids)
          return {} if run_ids.empty?

          grouped = Hash.new { |hash, key| hash[key] = [] }
          search_ds.where(run_id: run_ids).all.each { |row| grouped[row[:run_id]] << row }
          grouped.transform_values { |rows| extract_search_hash(rows) }
        end

        # @api private
        # @since 0.1.0
        def extract_search_hash(rows)
          rows.each_with_object({}) do |row, out|
            type = row[:attr_type].to_sym
            col = SEARCH_COLUMNS.fetch(type)
            val = row[col]
            out[row[:name].dup.freeze] = type == :time ? from_db_time(val) : val
          end
        end

        # Applies declared search attribute filters via 100% Sequel DSL (zero `Sequel.lit`).
        #
        # @api private
        # @since 0.1.0
        def apply_search_filters(dataset, filters)
          runs_table = @tables[:runs]
          filters.reduce(dataset) { |ds, filter| apply_single_search_filter(ds, runs_table, filter) }
        end

        # @api private
        # @since 0.1.0
        def apply_single_search_filter(ds, runs_table, filter)
          col = SEARCH_COLUMNS.fetch(filter.type)
          base_sub = search_ds.where(run_id: Sequel[runs_table][:run_id], name: filter.name)

          case filter.kind
          when :null
            ds.where(~base_sub.exclude(col => nil).exists)
          when :eq
            ds.where(base_sub.where(col => normalize_filter_value(filter.type, filter.value)).exists)
          when :range
            ds.where(apply_range_search_filter(base_sub.exclude(col => nil), col, filter).exists)
          else
            ds
          end
        end

        # @api private
        # @since 0.1.0
        def apply_range_search_filter(sub, col, filter)
          col_expr = Sequel[col]
          unless filter.range_begin.nil?
            sub = sub.where(col_expr >= normalize_filter_value(filter.type, filter.range_begin))
          end
          unless filter.range_end.nil?
            bound = normalize_filter_value(filter.type, filter.range_end)
            sub = sub.where(filter.exclude_end ? (col_expr < bound) : (col_expr <= bound))
          end
          sub
        end

        # @api private
        # @since 0.1.0
        def normalize_filter_value(type, value)
          type == :time ? to_utc(value) : value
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
