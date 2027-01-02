# frozen_string_literal: true

require "dry/monads"
require "monitor"

module Mankai
  module Workflows
    module Stores
      # Thread-safe in-memory workflow store for tests and development.
      #
      # Guards all mutable internal state with a `Mutex`, returns immutable/copied values, and
      # never invokes caller blocks or `after_commit` callbacks while holding its internal lock.
      # Supports an optional payload {Codec} encoding payloads at rest.
      #
      # @api public
      # @since 0.1.0
      class Memory
        include Dry::Monads[:result]
        include Store

        # Sentinel distinguishing omitted optional fields from explicit `nil`.
        #
        # @api private
        # @since 0.1.0
        UNSET = Object.new.freeze

        # Activity statuses that are immediately cancelled when a run or scope cancels.
        #
        # @api private
        # @since 0.1.0
        CANCELLABLE_ACTIVITY_STATUSES = %w[scheduled held].freeze

        # @param codec [#encode, #decode, nil] optional stateless payload codec
        #
        # @api public
        # @since 0.1.0
        def initialize(codec: nil)
          @codec = Codec.validate!(codec)
          @mutex = Mutex.new
          @runs = {}
          @open_runs = {}
          @suspended = {}
          @events = {}
          @activities = {}
          @timers = {}
          @updates = {}
          @search = {}
          @workflow_monitors = {}
          @tx_key = :"mankai_workflows_memory_tx_#{object_id}"
        end

        # Executes `block` inside a transaction with rollback support and deferred `after_commit`
        # callbacks. Never holds the internal mutex while yielding.
        #
        # @return [Object]
        #
        # @api public
        # @since 0.1.0
        def transaction
          tx = current_tx
          return yield if tx

          tx = {undo: [], after_commit: []}
          Thread.current[@tx_key] = tx
          rolled_back = false
          begin
            yield
          rescue Store::Rollback
            rolled_back = true
            rollback_tx(tx)
            nil
          rescue Exception # rubocop:disable Lint/RescueException
            rolled_back = true
            rollback_tx(tx)
            raise
          ensure
            Thread.current[@tx_key] = nil
            run_after_commit(tx[:after_commit]) unless rolled_back
          end
        end

        # Registers a callback to run after the outermost transaction commits (or immediately if
        # not inside a transaction).
        #
        # @return [nil]
        #
        # @api public
        # @since 0.1.0
        def after_commit(&block)
          raise ArgumentError, "after_commit requires a block" unless block

          tx = current_tx
          if tx
            tx[:after_commit] << block
          else
            yield
          end
          nil
        end

        # Atomically creates a new workflow run (enforcing open-run uniqueness and `id_reuse`) and
        # appends its `WorkflowStarted` event at seq 1.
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
          utc_started = normalize_utc(started_at)
          utc_deadline = normalize_utc(execution_deadline)
          encoded_started_data = encode_started_event(
            type: type, input: input, queue: queue, execution_deadline: utc_deadline, metadata: metadata
          )
          row = build_run_row(
            workflow_id: workflow_id, run_id: run_id, type: type, queue: queue,
            input: encode_payload(input), memo: encode_payload(memo),
            parent_run_id: parent_run_id, parent_workflow_id: parent_workflow_id,
            parent_seq: parent_seq, parent_close_policy: parent_close_policy,
            child_depth: child_depth, continued_from_run_id: continued_from_run_id,
            continuation_count: continuation_count, history_length: 1,
            execution_deadline: utc_deadline, started_at: utc_started
          )

          outcome = @mutex.synchronize do
            existing = check_existing_open_run(workflow_id, id_conflict)
            next existing if existing

            reuse_failure = check_id_reuse(workflow_id, id_reuse)
            next reuse_failure if reuse_failure

            persist_new_run_unlocked(row, encoded_started_data, utc_started, search_attributes)
            [:ok, row, (@search[run_id] || {}).dup]
          end
          return outcome if outcome.is_a?(Dry::Monads::Result)

          Success(materialize_run(outcome[1], outcome[2]))
        end

        # Serializes mutations for an open workflow id using a per-workflow reentrant monitor,
        # yielding the open {RunDescription} (or `nil`) outside the store mutex.
        #
        # @param workflow_id [String]
        # @return [Object]
        #
        # @api public
        # @since 0.1.0
        def with_open_run_lock(workflow_id)
          monitor = @mutex.synchronize { @workflow_monitors[workflow_id] ||= Monitor.new }
          monitor.synchronize do
            run = find_open_run(workflow_id)
            yield run
          end
        end

        # @param run_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_run(run_id)
          row, search = @mutex.synchronize do
            r = @runs[run_id]
            r ? [r, (@search[run_id] || {}).dup] : [nil, nil]
          end
          row ? materialize_run(row, search) : nil
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_latest_run(workflow_id)
          row, search = @mutex.synchronize do
            r = latest_run_row_unlocked(workflow_id)
            r ? [r, (@search[r[:run_id]] || {}).dup] : [nil, nil]
          end
          row ? materialize_run(row, search) : nil
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_open_run(workflow_id)
          row, search = @mutex.synchronize do
            run_id = @open_runs[workflow_id]
            r = run_id ? @runs[run_id] : nil
            r ? [r, (@search[run_id] || {}).dup] : [nil, nil]
          end
          row ? materialize_run(row, search) : nil
        end

        # Returns open child runs whose `parent_run_id` matches the given run id.
        #
        # @param parent_run_id [String]
        # @return [Array<RunDescription>]
        #
        # @api public
        # @since 0.1.0
        def find_open_children(parent_run_id:)
          pairs = @mutex.synchronize do
            @open_runs.each_value.filter_map do |run_id|
              r = @runs[run_id]
              next unless r && r[:parent_run_id] == parent_run_id

              [r, (@search[run_id] || {}).dup]
            end
          end
          pairs.map { |row, search| materialize_run(row, search) }
        end

        # Lists runs newest `run_id` first, filtered by optional `type`, `status`, and
        # `filters` (array of {SearchAttributes::Filter}), paged by run-id cursor `after`.
        #
        # @param type [String, nil]
        # @param status [String, nil]
        # @param filters [Array<SearchAttributes::Filter>, nil]
        # @param limit [Integer]
        # @param after [String, nil]
        # @return [Page]
        #
        # @api public
        # @since 0.1.0
        def list_runs(type: nil, status: nil, filters: nil, limit: 50, after: nil)
          page_pairs, has_more = @mutex.synchronize do
            sorted = @runs.values
              .select { |row| matches_run_filter?(row, type: type, status: status, filters: filters, after: after) }
              .sort_by { |row| row[:run_id] }
              .reverse
            slice = sorted.first(limit + 1)
            more = slice.length > limit
            rows = more ? slice.first(limit) : slice
            [rows.map { |row| [row, (@search[row[:run_id]] || {}).dup] }, more]
          end

          items = page_pairs.map { |row, search| materialize_run(row, search) }
          Page.new(items: items, next_cursor: has_more ? items.last.run_id : nil)
        end

        # @param run_id [String]
        # @return [Array<HistoryEvent>]
        #
        # @api public
        # @since 0.1.0
        def load_events(run_id)
          raw_list = @mutex.synchronize { (@events[run_id] || []).dup }
          raw_list.map { |entry| materialize_event(entry) }
        end

        # Appends events with consecutive `seq` values starting after the run's current
        # `history_length`.
        #
        # @param run_id [String]
        # @param events [Array<Hash, HistoryEvent>]
        # @return [Array<HistoryEvent>]
        #
        # @api public
        # @since 0.1.0
        def append_events(run_id, events)
          return [] if events.empty?

          prepared = events.map { |entry| prepare_event_payload(entry) }
          appended = @mutex.synchronize { append_prepared_events_unlocked(run_id, prepared) }
          appended.map { |entry| materialize_event(entry) }
        end

        # Updates a run's status and outcome fields, releasing its open-run slot and cancelling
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
          encoded_result = result.equal?(UNSET) ? UNSET : encode_payload(result)
          encoded_error = encode_error_update(error)
          closed_update_reply = Status.closed?(status) ? encode_closed_update_reply : nil

          row, search = @mutex.synchronize do
            existing = @runs[run_id]
            return nil unless existing

            utc_updated = normalize_utc(updated_at)
            updated = apply_run_updates(
              existing,
              status: status, close_reason: close_reason, result: encoded_result,
              error: encoded_error, closed_at: closed_at, updated_at: utc_updated
            )
            persist_run_update_unlocked(existing, updated, status, utc_updated, closed_update_reply)
            [updated, (@search[run_id] || {}).dup]
          end
          materialize_run(row, search)
        end

        # Atomically closes `old_run_id` as `continued_as_new`, creates `new_run_id` with carried
        # signals, and repoints `open_runs` to `new_run_id`.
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
          utc_started = normalize_utc(started_at)
          utc_deadline = normalize_utc(execution_deadline)
          encoded_started = encode_started_event(
            type: type, input: input, queue: queue, execution_deadline: utc_deadline, metadata: metadata
          )
          prepared_close = close_event ? prepare_event_payload(close_event) : nil
          prepared_carried = carried_events.map { |evt| prepare_event_payload(evt) }
          closed_update_reply = encode_closed_update_reply
          new_row = build_run_row(
            workflow_id: workflow_id, run_id: new_run_id, type: type, queue: queue,
            input: encode_payload(input), memo: encode_payload(memo),
            parent_run_id: parent_run_id, parent_workflow_id: parent_workflow_id,
            parent_seq: parent_seq, parent_close_policy: parent_close_policy,
            child_depth: child_depth, continued_from_run_id: old_run_id,
            continuation_count: continuation_count, history_length: 1 + prepared_carried.length,
            execution_deadline: utc_deadline, started_at: utc_started
          )

          row, search = @mutex.synchronize do
            close_continued_run_unlocked(old_run_id, prepared_close, utc_started, closed_update_reply)
            insert_continued_run_unlocked(
              old_run_id: old_run_id, new_row: new_row, encoded_started: encoded_started,
              prepared_carried: prepared_carried, search_attributes: search_attributes,
              utc_started: utc_started
            )
            [new_row, (@search[new_run_id] || {}).dup]
          end
          materialize_run(row, search)
        end

        # Sets or clears the suspended flag on an open workflow run.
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
          row, search = @mutex.synchronize do
            run_id = @open_runs[workflow_id]
            return nil unless run_id

            existing = @runs[run_id]
            return nil unless existing

            prev_suspended = @suspended[workflow_id]
            @suspended[workflow_id] = suspended ? true : false
            updated = existing.merge(status: status.dup.freeze, updated_at: normalize_utc(updated_at))
            @runs[run_id] = updated
            record_undo do
              @suspended[workflow_id] = prev_suspended
              @runs[run_id] = existing
            end
            [updated, (@search[run_id] || {}).dup]
          end
          materialize_run(row, search)
        end

        # @param workflow_id [String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def suspended?(workflow_id:)
          @mutex.synchronize { @suspended[workflow_id] == true && @open_runs.key?(workflow_id) }
        end

        # Creates a durable scheduled activity row.
        #
        # @return [Store::ActivityRecord]
        #
        # @api public
        # @since 0.1.0
        def create_activity(run_id:, seq:, key:, queue:, retry_policy:, timeouts:, scheduled_at:)
          utc_scheduled = normalize_utc(scheduled_at)
          row = {
            run_id: run_id.dup.freeze,
            seq: seq,
            key: key.dup.freeze,
            queue: queue.dup.freeze,
            status: "scheduled",
            attempt: 1,
            retry_policy: Values.deep_freeze(retry_policy),
            timeouts: Values.deep_freeze(timeouts),
            first_scheduled_at: utc_scheduled,
            scheduled_at: utc_scheduled,
            started_at: nil,
            last_error: nil,
            closed_at: nil,
            token_digest: nil,
            heartbeat_at: nil,
            heartbeat_details: nil,
            cancel_requested: false
          }

          @mutex.synchronize do
            bucket = @activities[run_id] ||= {}
            bucket[seq] = row
            record_undo { bucket.delete(seq) }
          end
          materialize_activity(row)
        end

        # @param run_id [String]
        # @param seq [Integer]
        # @return [Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_activity(run_id:, seq:)
          row = @mutex.synchronize { @activities.dig(run_id, seq) }
          row ? materialize_activity(row) : nil
        end

        # Finds an open activity attempt by its unique SHA-256 completion `token_digest`.
        #
        # @param token_digest [String]
        # @return [Array(RunDescription, Store::ActivityRecord), nil]
        #
        # @api public
        # @since 0.1.0
        def find_activity_by_token_digest(token_digest:)
          found_run, found_search, found_act = @mutex.synchronize do
            find_activity_match_unlocked(token_digest)
          end
          return nil unless found_run && found_act

          [materialize_run(found_run, found_search), materialize_activity(found_act)]
        end

        # Atomically transitions an activity row from `scheduled` to `running` for `attempt`.
        #
        # @return [Store::ActivityRecord, nil] updated record if claimed, else `nil`
        #
        # @api public
        # @since 0.1.0
        def claim_activity_attempt(run_id:, seq:, attempt:, started_at:)
          row = @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            return nil unless existing && existing[:status] == "scheduled" && existing[:attempt] == attempt

            updated = existing.merge(status: "running", started_at: normalize_utc(started_at))
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            updated
          end
          materialize_activity(row)
        end

        # Marks a queued (`scheduled`) activity attempt as `held` while its run is suspended.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def hold_activity_attempt(run_id:, seq:, attempt:)
          @mutex.synchronize do
            run_row = @runs[run_id]
            return false unless run_row && @open_runs[run_row[:workflow_id]] == run_id
            return false unless @suspended[run_row[:workflow_id]] == true

            existing = @activities.dig(run_id, seq)
            return false unless existing && existing[:status] == "scheduled" && existing[:attempt] == attempt

            updated = existing.merge(status: "held")
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            true
          end
        end

        # Releases all `held` activity attempts for `run_id` back to `scheduled` on resume.
        #
        # @param run_id [String]
        # @return [Array<Store::ActivityRecord>]
        #
        # @api public
        # @since 0.1.0
        def release_held_activities(run_id:)
          rows = @mutex.synchronize do
            bucket = @activities[run_id]
            return [] unless bucket

            released = []
            bucket.each do |seq, existing|
              next unless existing[:status] == "held"

              updated = existing.merge(status: "scheduled")
              bucket[seq] = updated
              record_undo { bucket[seq] = existing }
              released << updated
            end
            released
          end
          rows.map { |row| materialize_activity(row) }
        end

        # Stores a unique SHA-256 completion `token_digest` on an active `running` activity attempt.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def set_activity_completion_token(run_id:, seq:, attempt:, token_digest:)
          @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            return false unless existing && existing[:status] == "running" && existing[:attempt] == attempt
            return false unless existing[:token_digest].nil?

            updated = existing.merge(token_digest: token_digest.dup.freeze)
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            true
          end
        end

        # Records a throttled activity heartbeat and returns `{ok:, cancel_requested:}`.
        #
        # @return [Hash{Symbol => Boolean}]
        #
        # @api public
        # @since 0.1.0
        def record_activity_heartbeat(run_id:, seq:, attempt:, heartbeat_at:, details: UNSET)
          encoded_details = details.equal?(UNSET) ? UNSET : encode_payload(details)
          @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            unless existing && existing[:status] == "running" && existing[:attempt] == attempt
              return {ok: false,
                      cancel_requested: false}
            end

            updates = {heartbeat_at: normalize_utc(heartbeat_at)}
            updates[:heartbeat_details] = encoded_details unless encoded_details.equal?(UNSET)
            updated = existing.merge(updates)
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            {ok: true, cancel_requested: updated[:cancel_requested] == true}
          end
        end

        # Atomically marks a running attempt as `completed`, fencing stale attempts.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def complete_activity_attempt(run_id:, seq:, attempt:, closed_at:)
          @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            return false unless existing && existing[:status] == "running" && existing[:attempt] == attempt

            updated = existing.merge(status: "completed", closed_at: normalize_utc(closed_at), token_digest: nil)
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            true
          end
        end

        # Atomically advances an activity row to `next_attempt` (`scheduled`) for retry,
        # preserving `heartbeat_details` so the next attempt can resume from progress.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def reschedule_activity_attempt(run_id:, seq:, attempt:, next_attempt:, scheduled_at:, last_error:)
          encoded_error = encode_payload(last_error)
          @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            return false unless existing && existing[:attempt] == attempt && %w[scheduled
                                                                                running].include?(existing[:status])

            updated = existing.merge(
              status: "scheduled",
              attempt: next_attempt,
              scheduled_at: normalize_utc(scheduled_at),
              started_at: nil,
              heartbeat_at: nil,
              token_digest: nil,
              cancel_requested: false,
              last_error: encoded_error
            )
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            true
          end
        end

        # Atomically marks an activity row as terminally `failed` or `timed_out`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fail_activity_attempt(run_id:, seq:, attempt:, status:, closed_at:, last_error:)
          encoded_error = encode_payload(last_error)
          @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            return false unless existing && existing[:attempt] == attempt && %w[scheduled running
                                                                                held].include?(existing[:status])

            updated = existing.merge(
              status: status.dup.freeze,
              closed_at: normalize_utc(closed_at),
              token_digest: nil,
              last_error: encoded_error
            )
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = existing }
            true
          end
        end

        # Marks all unstarted (`scheduled`/`held`) activities for `run_id` as `cancelled` and flags
        # any `running` activities with `cancel_requested = true` (invalidating tokens on close).
        #
        # @param run_id [String]
        # @param closed_at [Time]
        # @return [Array<Integer>] cancelled activity `seq` values
        #
        # @api public
        # @since 0.1.0
        def cancel_pending_activities(run_id:, closed_at:)
          @mutex.synchronize { cancel_pending_activities_unlocked(run_id, normalize_utc(closed_at)) }
        end

        # Cancels a specific activity by `(run_id, seq)`: marks `scheduled`/`held` as `cancelled`,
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
          utc_closed = normalize_utc(closed_at)
          @mutex.synchronize do
            existing = @activities.dig(run_id, seq)
            return false unless existing

            if %w[scheduled held].include?(existing[:status])
              updated = existing.merge(status: "cancelled", closed_at: utc_closed, token_digest: nil)
              @activities[run_id][seq] = updated
              record_undo { @activities[run_id][seq] = existing }
              true
            elsif existing[:status] == "running"
              updated = existing.merge(cancel_requested: true)
              @activities[run_id][seq] = updated
              record_undo { @activities[run_id][seq] = existing }
              true
            else
              false
            end
          end
        end

        # @param run_id [String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def open_activities?(run_id)
          @mutex.synchronize do
            bucket = @activities[run_id]
            return false unless bucket

            open_statuses = %w[scheduled running held]
            bucket.values.any? { |row| open_statuses.include?(row[:status]) }
          end
        end

        # Creates a durable scheduled timer row.
        #
        # @return [Store::TimerRecord]
        #
        # @api public
        # @since 0.1.0
        def create_timer(run_id:, seq:, fire_at:)
          record = Store::TimerRecord.new(
            run_id: run_id.dup.freeze,
            seq: seq,
            fire_at: normalize_utc(fire_at),
            status: "scheduled"
          )

          @mutex.synchronize do
            bucket = @timers[run_id] ||= {}
            bucket[seq] = record
            record_undo { bucket.delete(seq) }
          end
          record
        end

        # @param run_id [String]
        # @param seq [Integer]
        # @return [Store::TimerRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_timer(run_id:, seq:)
          @mutex.synchronize { @timers.dig(run_id, seq) }
        end

        # Atomically transitions a timer from `scheduled` to `fired`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fire_timer(run_id:, seq:)
          transition_timer(run_id: run_id, seq: seq, to: "fired")
        end

        # Atomically transitions a timer from `scheduled` to `cancelled`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def cancel_timer(run_id:, seq:)
          transition_timer(run_id: run_id, seq: seq, to: "cancelled")
        end

        # Cancels all `scheduled` timers for `run_id`.
        #
        # @param run_id [String]
        # @return [Array<Integer>] cancelled timer `seq` values
        #
        # @api public
        # @since 0.1.0
        def cancel_active_timers(run_id:)
          @mutex.synchronize { cancel_active_timers_unlocked(run_id) }
        end

        # Creates or finds an idempotent update row on `(run_id, update_id)`.
        #
        # @return [Array(Symbol, Store::UpdateRecord)] `:created`, `:existing`, or `:conflict`
        #
        # @api public
        # @since 0.1.0
        def create_or_find_update(run_id:, update_id:, name:, request_digest:, data:, created_at:)
          utc_now = normalize_utc(created_at)
          encoded_data = encode_payload(data)
          status, row = @mutex.synchronize do
            bucket = @updates[run_id] ||= {}
            existing = bucket[update_id]
            if existing
              outcome = existing[:request_digest] == request_digest ? :existing : :conflict
              [outcome, existing]
            else
              fresh = {
                run_id: run_id.dup.freeze,
                update_id: update_id.dup.freeze,
                name: name.dup.freeze,
                status: "accepted",
                request_digest: request_digest.dup.freeze,
                data: encoded_data,
                reply: nil,
                created_at: utc_now,
                updated_at: utc_now
              }
              bucket[update_id] = fresh
              record_undo { bucket.delete(update_id) }
              [:created, fresh]
            end
          end
          [status, materialize_update(row)]
        end

        # Finds an update row by `update_id` (optionally scoped to `run_id`).
        #
        # @param update_id [String]
        # @param run_id [String, nil]
        # @return [Store::UpdateRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_update(update_id:, run_id: nil)
          row = @mutex.synchronize do
            if run_id
              @updates.dig(run_id, update_id)
            else
              found = nil
              @updates.each_value do |bucket|
                if bucket.key?(update_id)
                  found = bucket[update_id]
                  break
                end
              end
              found
            end
          end
          row ? materialize_update(row) : nil
        end

        # Records the final outcome (`completed` / `faulted` / `rejected`) and reply for an update.
        #
        # @return [Store::UpdateRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def complete_update(run_id:, update_id:, status:, reply:, updated_at:)
          encoded_reply = encode_payload(reply)
          utc_now = normalize_utc(updated_at)
          row = @mutex.synchronize do
            existing = @updates.dig(run_id, update_id)
            return nil unless existing

            updated = existing.merge(
              status: status.dup.freeze,
              reply: encoded_reply,
              updated_at: utc_now
            )
            @updates[run_id][update_id] = updated
            record_undo { @updates[run_id][update_id] = existing }
            updated
          end
          materialize_update(row)
        end

        # Upserts plaintext typed search attributes for `run_id`.
        #
        # @param run_id [String]
        # @param attributes [Hash{String => Hash}] `{name => {"type" => ..., "value" => ...}}`
        # @return [Hash{String => Object}]
        #
        # @api public
        # @since 0.1.0
        def upsert_search_attributes(run_id:, attributes:)
          @mutex.synchronize do
            prev = (@search[run_id] || {}).dup
            bucket = @search[run_id] ||= {}
            attributes.each do |name, entry|
              val = entry["value"]
              if val.nil?
                bucket.delete(name)
              else
                bucket[name] = entry["type"] == "time" ? normalize_utc(val) : Values.deep_freeze(val)
              end
            end
            record_undo { @search[run_id] = prev }
            bucket.dup
          end
        end

        # Loads all search attributes for `run_id`.
        #
        # @param run_id [String]
        # @return [Hash{String => Object}]
        #
        # @api public
        # @since 0.1.0
        def load_search_attributes(run_id:)
          @mutex.synchronize { (@search[run_id] || {}).dup }
        end

        # Deletes closed runs whose `closed_at` is older than `before` in bounded batches.
        #
        # @param before [Time]
        # @param batch_size [Integer]
        # @return [Integer] count of deleted runs
        #
        # @api public
        # @since 0.1.0
        def delete_expired_closed_runs(before:, batch_size: 100)
          utc_cutoff = normalize_utc(before)
          @mutex.synchronize do
            expired_rows = @runs.values
              .select { |row| Status.closed?(row[:status]) && row[:closed_at] && row[:closed_at] < utc_cutoff }
              .first(batch_size)

            expired_rows.each { |row| delete_run_unlocked(row[:run_id]) }
            evict_unused_monitors_unlocked(expired_rows.map { |row| row[:workflow_id] }.uniq)
            expired_rows.length
          end
        end

        # Exposes raw encoded payload for a run's column (intended for codec-at-rest verification).
        #
        # @api private
        # @since 0.1.0
        def raw_run_row(run_id)
          @mutex.synchronize { @runs[run_id]&.dup }
        end

        private

        # @api private
        # @since 0.1.0
        def evict_unused_monitors_unlocked(workflow_ids)
          workflow_ids.each do |wf_id|
            next if @open_runs.key?(wf_id)
            next if @runs.values.any? { |row| row[:workflow_id] == wf_id }

            @workflow_monitors.delete(wf_id)
          end
        end

        # @api private
        # @since 0.1.0
        def current_tx
          Thread.current[@tx_key]
        end

        # @api private
        # @since 0.1.0
        def record_undo(&block)
          tx = current_tx
          tx[:undo] << block if tx
        end

        # @api private
        # @since 0.1.0
        def rollback_tx(tx)
          @mutex.synchronize do
            tx[:undo].reverse_each(&:call)
          end
        end

        # @api private
        # @since 0.1.0
        def run_after_commit(callbacks)
          callbacks.each(&:call)
        end

        # @api private
        # @since 0.1.0
        def encode_payload(value)
          return nil if value.nil?

          Codec.encode(@codec, Values.dump(value))
        end

        # @api private
        # @since 0.1.0
        def decode_payload(raw)
          return nil if raw.nil?

          Values.load(Codec.decode(@codec, raw))
        end

        # @api private
        # @since 0.1.0
        def build_started_event_data(type:, input:, queue:, execution_deadline:, metadata:)
          data = {"type" => type, "input" => Values.deep_dup(input), "queue" => queue}
          data["execution_deadline"] = execution_deadline.iso8601(6) if execution_deadline
          data["metadata"] = Values.deep_dup(metadata) if metadata && !metadata.empty?
          data
        end

        # @api private
        # @since 0.1.0
        def check_existing_open_run(workflow_id, id_conflict)
          existing_run_id = @open_runs[workflow_id]
          return nil unless existing_run_id

          case id_conflict
          when :use_existing
            [:ok, @runs[existing_run_id], (@search[existing_run_id] || {}).dup]
          when :fail
            Failure[:already_started, existing_run_id]
          else
            raise ArgumentError, "Unknown id_conflict policy #{id_conflict.inspect}"
          end
        end

        # @api private
        # @since 0.1.0
        def check_id_reuse(workflow_id, id_reuse)
          latest = latest_run_row_unlocked(workflow_id)
          return nil unless latest

          case id_reuse
          when :allow
            nil
          when :reject
            Failure(:id_reuse_rejected)
          when :allow_if_faulted
            latest[:status] == Status::FAULTED ? nil : Failure(:id_reuse_rejected)
          else
            raise ArgumentError, "Unknown id_reuse policy #{id_reuse.inspect}"
          end
        end

        # @api private
        # @since 0.1.0
        def latest_run_row_unlocked(workflow_id)
          @runs.values.select { |row| row[:workflow_id] == workflow_id }.max_by { |row| row[:run_id] }
        end

        # @api private
        # @since 0.1.0
        def persist_new_run_unlocked(row, encoded_started_data, utc_started, search_attributes)
          run_id = row[:run_id]
          workflow_id = row[:workflow_id]
          @runs[run_id] = row
          @open_runs[workflow_id] = run_id
          @suspended[workflow_id] = false
          @events[run_id] = [
            {seq: 1, type: Engine::Events::WORKFLOW_STARTED, data: encoded_started_data, recorded_at: utc_started}
          ]
          store_initial_search_attributes_unlocked(run_id, search_attributes)
          record_undo { undo_new_run_unlocked(workflow_id, run_id) }
        end

        # @api private
        # @since 0.1.0
        def store_initial_search_attributes_unlocked(run_id, search_attributes)
          return unless search_attributes && !search_attributes.empty?

          bucket = {}
          search_attributes.each do |name, entry|
            next if entry["value"].nil?

            bucket[name] =
              entry["type"] == "time" ? normalize_utc(entry["value"]) : Values.deep_freeze(entry["value"])
          end
          @search[run_id] = bucket
        end

        # @api private
        # @since 0.1.0
        def undo_new_run_unlocked(workflow_id, run_id)
          @runs.delete(run_id)
          @open_runs.delete(workflow_id) if @open_runs[workflow_id] == run_id
          @suspended.delete(workflow_id)
          @events.delete(run_id)
          @search.delete(run_id)
        end

        # @api private
        # @since 0.1.0
        def materialize_run(row, search)
          RunDescription.new(
            **row.slice(
              :workflow_id, :run_id, :type, :status, :close_reason, :queue,
              :parent_run_id, :parent_workflow_id, :parent_seq, :parent_close_policy,
              :child_depth, :continued_from_run_id, :continuation_count, :history_length,
              :execution_deadline, :started_at, :closed_at, :updated_at
            ),
            input: decode_payload(row[:input]),
            result: decode_payload(row[:result]),
            error: Problem.from_h(decode_payload(row[:error])),
            memo: decode_payload(row[:memo]),
            search_attributes: search
          )
        end

        # @api private
        # @since 0.1.0
        def materialize_event(entry)
          HistoryEvent.new(
            seq: entry[:seq],
            type: entry[:type],
            data: decode_payload(entry[:data]) || {},
            recorded_at: entry[:recorded_at]
          )
        end

        # @api private
        # @since 0.1.0
        def materialize_activity(row)
          Store::ActivityRecord.new(
            run_id: row[:run_id],
            seq: row[:seq],
            key: row[:key],
            queue: row[:queue],
            status: row[:status],
            attempt: row[:attempt],
            retry_policy: row[:retry_policy],
            timeouts: row[:timeouts],
            first_scheduled_at: row[:first_scheduled_at],
            scheduled_at: row[:scheduled_at],
            started_at: row[:started_at],
            last_error: Values.deep_freeze(decode_payload(row[:last_error])),
            closed_at: row[:closed_at],
            token_digest: row[:token_digest],
            heartbeat_at: row[:heartbeat_at],
            heartbeat_details: Values.deep_freeze(decode_payload(row[:heartbeat_details])),
            cancel_requested: row[:cancel_requested]
          )
        end

        # @api private
        # @since 0.1.0
        def materialize_update(row)
          Store::UpdateRecord.new(
            run_id: row[:run_id],
            update_id: row[:update_id],
            name: row[:name],
            status: row[:status],
            request_digest: row[:request_digest],
            data: Values.deep_freeze(decode_payload(row[:data])),
            reply: Values.deep_freeze(decode_payload(row[:reply])),
            created_at: row[:created_at],
            updated_at: row[:updated_at]
          )
        end

        # @api private
        # @since 0.1.0
        def prepare_event_payload(entry)
          if entry.is_a?(HistoryEvent)
            {
              type: entry.type,
              data: encode_payload(entry.data),
              recorded_at: normalize_utc(entry.recorded_at)
            }
          else
            type = entry.key?(:type) ? entry[:type] : entry["type"]
            data = entry.key?(:data) ? entry[:data] : entry["data"]
            recorded_at = entry.key?(:recorded_at) ? entry[:recorded_at] : entry["recorded_at"]
            {
              type: type,
              data: encode_payload(data || {}),
              recorded_at: normalize_utc(recorded_at)
            }
          end
        end

        # @api private
        # @since 0.1.0
        def apply_run_updates(row, status:, close_reason:, result:, error:, closed_at:, updated_at:)
          updates = {status: status.dup.freeze, updated_at: updated_at}
          updates[:close_reason] = close_reason&.dup&.freeze unless close_reason.equal?(UNSET)
          updates[:result] = result unless result.equal?(UNSET)
          updates[:error] = error unless error.equal?(UNSET)
          updates[:closed_at] = normalize_utc(closed_at) unless closed_at.equal?(UNSET)
          row.merge(updates)
        end

        # @api private
        # @since 0.1.0
        def release_open_run_unlocked(workflow_id, run_id)
          return unless @open_runs[workflow_id] == run_id

          prev_suspended = @suspended.delete(workflow_id)
          @open_runs.delete(workflow_id)
          record_undo do
            @open_runs[workflow_id] = run_id
            @suspended[workflow_id] = prev_suspended unless prev_suspended.nil?
          end
        end

        # @api private
        # @since 0.1.0
        def cancel_pending_activities_unlocked(run_id, closed_at)
          bucket = @activities[run_id]
          return [] unless bucket

          cancelled = []
          bucket.each do |seq, row|
            if CANCELLABLE_ACTIVITY_STATUSES.include?(row[:status])
              bucket[seq] = row.merge(status: "cancelled", closed_at: closed_at, token_digest: nil)
              record_undo { bucket[seq] = row }
              cancelled << seq
            elsif row[:status] == "running"
              bucket[seq] = row.merge(cancel_requested: true, token_digest: nil)
              record_undo { bucket[seq] = row }
            end
          end
          cancelled
        end

        # @api private
        # @since 0.1.0
        def cancel_active_timers_unlocked(run_id)
          bucket = @timers[run_id]
          return [] unless bucket

          cancelled = []
          bucket.each do |seq, record|
            next unless record.status == "scheduled"

            bucket[seq] = record.with(status: "cancelled")
            record_undo { bucket[seq] = record }
            cancelled << seq
          end
          cancelled
        end

        # @api private
        # @since 0.1.0
        def transition_timer(run_id:, seq:, to:)
          @mutex.synchronize do
            record = @timers.dig(run_id, seq)
            return false unless record && record.status == "scheduled"

            @timers[run_id][seq] = record.with(status: to.dup.freeze)
            record_undo { @timers[run_id][seq] = record }
            true
          end
        end

        # @api private
        # @since 0.1.0
        def delete_run_unlocked(run_id)
          previous_run = @runs.delete(run_id)
          previous_events = @events.delete(run_id)
          previous_activities = @activities.delete(run_id)
          previous_timers = @timers.delete(run_id)
          previous_updates = @updates.delete(run_id)
          previous_search = @search.delete(run_id)
          record_undo do
            @runs[run_id] = previous_run if previous_run
            @events[run_id] = previous_events if previous_events
            @activities[run_id] = previous_activities if previous_activities
            @timers[run_id] = previous_timers if previous_timers
            @updates[run_id] = previous_updates if previous_updates
            @search[run_id] = previous_search if previous_search
          end
        end

        # @api private
        # @since 0.1.0
        def matches_run_filter?(row, type:, status:, filters:, after:)
          return false unless matches_basic_run_filter?(row, type: type, status: status, after: after)
          return true if filters.nil? || filters.empty?

          attrs = @search[row[:run_id]] || {}
          filters.all? { |filter| matches_search_filter?(attrs, filter) }
        end

        # @api private
        # @since 0.1.0
        def matches_basic_run_filter?(row, type:, status:, after:)
          return false if type && row[:type] != type
          return false if status && row[:status] != status

          !(after && row[:run_id] >= after)
        end

        # @api private
        # @since 0.1.0
        def matches_search_filter?(attrs, filter)
          has_key = attrs.key?(filter.name)
          val = has_key ? attrs[filter.name] : nil

          case filter.kind
          when :null then val.nil?
          when :eq then has_key && val == filter.value
          when :range then matches_range_filter?(val, filter)
          else false
          end
        end

        # @api private
        # @since 0.1.0
        def matches_range_filter?(val, filter)
          return false if val.nil?
          return false if !filter.range_begin.nil? && val < filter.range_begin
          return true if filter.range_end.nil?

          filter.exclude_end ? val < filter.range_end : val <= filter.range_end
        end

        # @api private
        # @since 0.1.0
        def append_prepared_events_unlocked(run_id, prepared)
          row = @runs[run_id]
          raise Error, "Unknown workflow run #{run_id.inspect}" unless row

          list = @events[run_id] ||= []
          previous_len = list.length
          base_seq = row[:history_length] + 1
          appended = prepared.each_with_index.map { |entry, idx| entry.merge(seq: base_seq + idx) }
          list.concat(appended)
          @runs[run_id] = row.merge(
            history_length: row[:history_length] + appended.length,
            updated_at: appended.last[:recorded_at] || row[:updated_at]
          )
          record_undo { rollback_events_unlocked(run_id, list, previous_len, row) }
          appended
        end

        # @api private
        # @since 0.1.0
        def rollback_events_unlocked(run_id, list, previous_len, previous_row)
          list.slice!(previous_len..-1)
          @runs[run_id] = previous_row
        end

        # @api private
        # @since 0.1.0
        def encode_started_event(type:, input:, queue:, execution_deadline:, metadata:)
          started_data = build_started_event_data(
            type: type, input: input, queue: queue, execution_deadline: execution_deadline, metadata: metadata
          )
          encode_payload(started_data)
        end

        # @api private
        # @since 0.1.0
        def build_run_row(
          workflow_id:, run_id:, type:, queue:, input:, memo:,
          parent_run_id:, parent_workflow_id:, parent_seq:, parent_close_policy:,
          child_depth:, continued_from_run_id:, continuation_count:,
          history_length:, execution_deadline:, started_at:
        )
          {
            workflow_id: workflow_id.dup.freeze, run_id: run_id.dup.freeze, type: type.dup.freeze,
            status: Status::PENDING, close_reason: nil, queue: queue.dup.freeze,
            input: input, result: nil, error: nil, memo: memo,
            parent_run_id: freeze_opt(parent_run_id), parent_workflow_id: freeze_opt(parent_workflow_id),
            parent_seq: parent_seq, parent_close_policy: freeze_opt(parent_close_policy),
            child_depth: child_depth, continued_from_run_id: freeze_opt(continued_from_run_id),
            continuation_count: continuation_count, history_length: history_length,
            execution_deadline: execution_deadline, started_at: started_at,
            closed_at: nil, updated_at: started_at
          }
        end

        # @api private
        # @since 0.1.0
        def freeze_opt(value)
          value&.dup&.freeze
        end

        # @api private
        # @since 0.1.0
        def encode_error_update(error)
          return UNSET if error.equal?(UNSET)

          encode_payload(error.is_a?(Problem) ? error.to_h : error)
        end

        # @api private
        # @since 0.1.0
        def encode_closed_update_reply
          encode_payload(Problem.runtime(detail: "Workflow closed before update completed").to_h)
        end

        # @api private
        # @since 0.1.0
        def fail_accepted_updates_unlocked(run_id, closed_at, encoded_reply)
          bucket = @updates[run_id]
          return unless bucket

          bucket.each do |update_id, row|
            next unless row[:status] == "accepted"

            bucket[update_id] = row.merge(status: "faulted", reply: encoded_reply, updated_at: closed_at)
            record_undo { bucket[update_id] = row }
          end
        end

        # @api private
        # @since 0.1.0
        def persist_run_update_unlocked(existing, updated, status, utc_updated, closed_update_reply = nil)
          run_id = existing[:run_id]
          @runs[run_id] = updated
          record_undo { @runs[run_id] = existing }
          return unless Status.closed?(status)

          closed_at = updated[:closed_at] || utc_updated
          release_open_run_unlocked(existing[:workflow_id], run_id)
          cancel_pending_activities_unlocked(run_id, closed_at)
          cancel_active_timers_unlocked(run_id)
          fail_accepted_updates_unlocked(run_id, closed_at, closed_update_reply)
        end

        # @api private
        # @since 0.1.0
        def close_continued_run_unlocked(old_run_id, prepared_close, utc_started, closed_update_reply = nil)
          raise Error, "Unknown workflow run #{old_run_id.inspect}" unless @runs[old_run_id]

          append_prepared_events_unlocked(old_run_id, [prepared_close]) if prepared_close
          latest_old = @runs[old_run_id]
          @runs[old_run_id] = latest_old.merge(
            status: Status::COMPLETED, close_reason: "continued_as_new",
            closed_at: utc_started, updated_at: utc_started
          )
          record_undo { @runs[old_run_id] = latest_old }
          cancel_pending_activities_unlocked(old_run_id, utc_started)
          cancel_active_timers_unlocked(old_run_id)
          fail_accepted_updates_unlocked(old_run_id, utc_started, closed_update_reply)
        end

        # @api private
        # @since 0.1.0
        def insert_continued_run_unlocked(
          old_run_id:, new_row:, encoded_started:, prepared_carried:, search_attributes:, utc_started:
        )
          workflow_id = new_row[:workflow_id]
          new_run_id = new_row[:run_id]
          prev_open = @open_runs[workflow_id]
          prev_suspended = @suspended[workflow_id]
          events_list = build_continued_events(encoded_started, prepared_carried, utc_started)
          @runs[new_run_id] = new_row
          @open_runs[workflow_id] = new_run_id
          @suspended[workflow_id] = false
          @events[new_run_id] = events_list
          if search_attributes
            store_initial_search_attributes_unlocked(new_run_id, search_attributes)
          elsif (carried_search = @search[old_run_id]) && !carried_search.empty?
            @search[new_run_id] = carried_search.dup
          end
          record_undo { undo_continued_run_unlocked(workflow_id, new_run_id, prev_open, prev_suspended) }
        end

        # @api private
        # @since 0.1.0
        def build_continued_events(encoded_started, prepared_carried, utc_started)
          list = [{seq: 1, type: Engine::Events::WORKFLOW_STARTED, data: encoded_started, recorded_at: utc_started}]
          prepared_carried.each_with_index { |entry, idx| list << entry.merge(seq: idx + 2) }
          list
        end

        # @api private
        # @since 0.1.0
        def undo_continued_run_unlocked(workflow_id, new_run_id, prev_open, prev_suspended)
          @runs.delete(new_run_id)
          @events.delete(new_run_id)
          @search.delete(new_run_id)
          @open_runs[workflow_id] = prev_open
          @suspended[workflow_id] = prev_suspended
        end

        # @api private
        # @since 0.1.0
        def find_activity_match_unlocked(token_digest)
          @activities.each do |run_id, bucket|
            row = bucket.values.find { |item| item[:token_digest] == token_digest }
            next unless row

            run_row = @runs[run_id]
            return [run_row, (@search[run_id] || {}).dup, row] if run_row
          end
          [nil, nil, nil]
        end

        # @api private
        # @since 0.1.0
        def normalize_utc(time)
          return nil if time.nil?

          time.is_a?(Time) ? time.getutc : time
        end
      end
    end
  end
end
