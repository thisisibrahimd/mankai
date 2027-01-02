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

        # @api public
        # @since 0.1.0
        def initialize
          @mutex = Mutex.new
          @runs = {}
          @open_runs = {}
          @events = {}
          @activities = {}
          @timers = {}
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
          id_reuse: :allow
        )
          utc_started = normalize_utc(started_at)
          utc_deadline = normalize_utc(execution_deadline)

          @mutex.synchronize do
            existing = check_existing_open_run(workflow_id, id_conflict)
            return existing if existing

            reuse_failure = check_id_reuse(workflow_id, id_reuse)
            return reuse_failure if reuse_failure

            run = build_new_run(
              workflow_id: workflow_id,
              run_id: run_id,
              type: type,
              queue: queue,
              input: input,
              execution_deadline: utc_deadline,
              started_at: utc_started
            )
            persist_new_run(run, utc_started, utc_deadline)
            Success(run)
          end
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
          @mutex.synchronize { @runs[run_id] }
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_latest_run(workflow_id)
          @mutex.synchronize { latest_run_unlocked(workflow_id) }
        end

        # @param workflow_id [String]
        # @return [RunDescription, nil]
        #
        # @api public
        # @since 0.1.0
        def find_open_run(workflow_id)
          @mutex.synchronize do
            run_id = @open_runs[workflow_id]
            run_id ? @runs[run_id] : nil
          end
        end

        # Lists runs newest `run_id` first, filtered by optional `type` and `status`, paged by
        # run-id cursor `after`.
        #
        # @param type [String, nil]
        # @param status [String, nil]
        # @param limit [Integer]
        # @param after [String, nil]
        # @return [Page]
        #
        # @api public
        # @since 0.1.0
        def list_runs(type: nil, status: nil, limit: 50, after: nil)
          @mutex.synchronize do
            sorted = @runs.values
              .select { |run| matches_run_filter?(run, type: type, status: status, after: after) }
              .sort_by(&:run_id)
              .reverse
            page_items = sorted.first(limit + 1)
            has_more = page_items.length > limit
            items = has_more ? page_items.first(limit) : page_items
            Page.new(items: items, next_cursor: has_more ? items.last.run_id : nil)
          end
        end

        # @param run_id [String]
        # @return [Array<HistoryEvent>]
        #
        # @api public
        # @since 0.1.0
        def load_events(run_id)
          @mutex.synchronize { (@events[run_id] || []).dup }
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

          @mutex.synchronize { append_events_unlocked(run_id, events) }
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
          @mutex.synchronize do
            run = @runs[run_id]
            return nil unless run

            previous_run = run
            utc_updated = normalize_utc(updated_at)
            updated = apply_run_updates(
              run,
              status: status,
              close_reason: close_reason,
              result: result,
              error: error,
              closed_at: closed_at,
              updated_at: utc_updated
            )
            @runs[run_id] = updated
            record_undo { @runs[run_id] = previous_run }

            if Status.closed?(status)
              release_open_run_unlocked(run.workflow_id, run_id)
              cancel_pending_activities_unlocked(run_id, updated.closed_at || utc_updated)
              cancel_active_timers_unlocked(run_id)
            end

            updated
          end
        end

        # Creates a scheduled activity row at attempt 1.
        #
        # @return [Store::ActivityRecord]
        #
        # @api public
        # @since 0.1.0
        def create_activity(run_id:, seq:, key:, queue:, retry_policy:, timeouts:, scheduled_at:)
          utc_time = normalize_utc(scheduled_at)
          record = Store::ActivityRecord.new(
            run_id: run_id.dup.freeze,
            seq: seq,
            key: key.dup.freeze,
            queue: queue.dup.freeze,
            status: "scheduled",
            attempt: 1,
            retry_policy: Values.deep_freeze(retry_policy),
            timeouts: Values.deep_freeze(timeouts),
            first_scheduled_at: utc_time,
            scheduled_at: utc_time,
            started_at: nil,
            last_error: nil,
            closed_at: nil
          )
          @mutex.synchronize do
            bucket = @activities[run_id] ||= {}
            bucket[seq] = record
            record_undo { bucket.delete(seq) }
            record
          end
        end

        # @return [Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_activity(run_id:, seq:)
          @mutex.synchronize { @activities.dig(run_id, seq) }
        end

        # Atomically transitions a matching scheduled activity attempt to `"running"`.
        #
        # @return [Store::ActivityRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def claim_activity_attempt(run_id:, seq:, attempt:, started_at:)
          @mutex.synchronize do
            record = @activities.dig(run_id, seq)
            return nil unless record && record.status == "scheduled" && record.attempt == attempt

            updated = record.with(status: "running", started_at: normalize_utc(started_at))
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = record }
            updated
          end
        end

        # Atomically completes a running activity attempt if the attempt fence matches.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def complete_activity_attempt(run_id:, seq:, attempt:, closed_at:)
          @mutex.synchronize do
            record = @activities.dig(run_id, seq)
            return false unless record && record.status == "running" && record.attempt == attempt

            updated = record.with(status: "completed", closed_at: normalize_utc(closed_at))
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = record }
            true
          end
        end

        # Atomically reschedules a matching activity attempt to `next_attempt`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def reschedule_activity_attempt(run_id:, seq:, attempt:, next_attempt:, scheduled_at:, last_error:)
          @mutex.synchronize do
            record = @activities.dig(run_id, seq)
            return false unless record && %w[scheduled running].include?(record.status) && record.attempt == attempt

            updated = record.with(
              status: "scheduled",
              attempt: next_attempt,
              scheduled_at: normalize_utc(scheduled_at),
              started_at: nil,
              last_error: Values.deep_freeze(last_error)
            )
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = record }
            true
          end
        end

        # Atomically closes a matching activity attempt as failed or timed_out.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fail_activity_attempt(run_id:, seq:, attempt:, closed_at:, last_error:, status: "failed")
          @mutex.synchronize do
            record = @activities.dig(run_id, seq)
            return false unless record && %w[scheduled running].include?(record.status) && record.attempt == attempt

            updated = record.with(
              status: status.dup.freeze,
              closed_at: normalize_utc(closed_at),
              last_error: Values.deep_freeze(last_error)
            )
            @activities[run_id][seq] = updated
            record_undo { @activities[run_id][seq] = record }
            true
          end
        end

        # Cancels all unstarted (`"scheduled"`) activities for `run_id`.
        #
        # @return [Array<Integer>] cancelled activity seq numbers
        #
        # @api public
        # @since 0.1.0
        def cancel_pending_activities(run_id:, closed_at:)
          @mutex.synchronize { cancel_pending_activities_unlocked(run_id, normalize_utc(closed_at)) }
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

            open_statuses = %w[scheduled running]
            bucket.values.any? { |record| open_statuses.include?(record.status) }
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
            record
          end
        end

        # @return [Store::TimerRecord, nil]
        #
        # @api public
        # @since 0.1.0
        def find_timer(run_id:, seq:)
          @mutex.synchronize { @timers.dig(run_id, seq) }
        end

        # Atomically transitions a scheduled timer to `"fired"`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def fire_timer(run_id:, seq:)
          transition_timer(run_id: run_id, seq: seq, to: "fired")
        end

        # Atomically transitions a scheduled timer to `"cancelled"`.
        #
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def cancel_timer(run_id:, seq:)
          transition_timer(run_id: run_id, seq: seq, to: "cancelled")
        end

        # Cancels all scheduled timers for `run_id`.
        #
        # @return [Array<Integer>] cancelled timer seq numbers
        #
        # @api public
        # @since 0.1.0
        def cancel_active_timers(run_id:)
          @mutex.synchronize { cancel_active_timers_unlocked(run_id) }
        end

        # Deletes closed runs with `closed_at < before` (oldest `run_id` first) and all associated
        # events, activities, and timers. Never deletes open runs.
        #
        # @param before [Time]
        # @param batch_size [Integer]
        # @return [Integer] number of runs deleted
        #
        # @api public
        # @since 0.1.0
        def delete_expired_closed_runs(before:, batch_size: 100)
          cutoff = normalize_utc(before)
          @mutex.synchronize do
            expired_ids = @runs.values
              .select { |run| run.closed? && run.closed_at && run.closed_at < cutoff }
              .sort_by(&:run_id)
              .first(batch_size)
              .map(&:run_id)

            expired_ids.each { |run_id| delete_run_unlocked(run_id) }
            expired_ids.length
          end
        end

        private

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
        def check_existing_open_run(workflow_id, id_conflict)
          existing_run_id = @open_runs[workflow_id]
          return nil unless existing_run_id

          case id_conflict
          when :use_existing
            Success(@runs[existing_run_id])
          when :fail
            Failure[:already_started, existing_run_id]
          else
            raise ArgumentError, "Unknown id_conflict policy #{id_conflict.inspect}"
          end
        end

        # @api private
        # @since 0.1.0
        def check_id_reuse(workflow_id, id_reuse)
          latest = latest_run_unlocked(workflow_id)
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
        def latest_run_unlocked(workflow_id)
          @runs.values.select { |run| run.workflow_id == workflow_id }.max_by(&:run_id)
        end

        # @api private
        # @since 0.1.0
        def build_new_run(workflow_id:, run_id:, type:, queue:, input:, execution_deadline:, started_at:)
          RunDescription.new(
            workflow_id: workflow_id,
            run_id: run_id,
            type: type,
            status: Status::PENDING,
            queue: queue,
            input: input,
            history_length: 1,
            execution_deadline: execution_deadline,
            started_at: started_at,
            updated_at: started_at
          )
        end

        # @api private
        # @since 0.1.0
        def persist_new_run(run, utc_started, utc_deadline)
          started_data = {
            "type" => run.type,
            "input" => Values.deep_dup(run.input),
            "queue" => run.queue
          }
          started_data["execution_deadline"] = utc_deadline.iso8601(6) if utc_deadline
          started_event = HistoryEvent.new(
            seq: 1,
            type: Engine::Events::WORKFLOW_STARTED,
            data: started_data,
            recorded_at: utc_started
          )

          @runs[run.run_id] = run
          @open_runs[run.workflow_id] = run.run_id
          @events[run.run_id] = [started_event]
          record_undo do
            @runs.delete(run.run_id)
            @open_runs.delete(run.workflow_id) if @open_runs[run.workflow_id] == run.run_id
            @events.delete(run.run_id)
          end
        end

        # @api private
        # @since 0.1.0
        def build_history_event(entry, seq)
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
        def apply_run_updates(run, status:, close_reason:, result:, error:, closed_at:, updated_at:)
          updates = {status: status.dup.freeze, updated_at: updated_at}
          updates[:close_reason] = close_reason&.dup&.freeze unless close_reason.equal?(UNSET)
          updates[:result] = Values.deep_freeze(result) unless result.equal?(UNSET)
          updates[:error] = error.is_a?(Hash) ? Problem.from_h(error) : error unless error.equal?(UNSET)
          updates[:closed_at] = normalize_utc(closed_at) unless closed_at.equal?(UNSET)
          run.with(**updates)
        end

        # @api private
        # @since 0.1.0
        def release_open_run_unlocked(workflow_id, run_id)
          return unless @open_runs[workflow_id] == run_id

          @open_runs.delete(workflow_id)
          record_undo { @open_runs[workflow_id] = run_id }
        end

        # @api private
        # @since 0.1.0
        def cancel_pending_activities_unlocked(run_id, closed_at)
          bucket = @activities[run_id]
          return [] unless bucket

          cancelled = []
          bucket.each do |seq, record|
            next unless record.status == "scheduled"

            bucket[seq] = record.with(status: "cancelled", closed_at: closed_at)
            record_undo { bucket[seq] = record }
            cancelled << seq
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
          record_undo do
            @runs[run_id] = previous_run if previous_run
            @events[run_id] = previous_events if previous_events
            @activities[run_id] = previous_activities if previous_activities
            @timers[run_id] = previous_timers if previous_timers
          end
        end

        # @api private
        # @since 0.1.0
        def matches_run_filter?(run, type:, status:, after:)
          return false if type && run.type != type
          return false if status && run.status != status
          return false if after && run.run_id >= after

          true
        end

        # @api private
        # @since 0.1.0
        def append_events_unlocked(run_id, events)
          run = @runs[run_id]
          raise Error, "Unknown workflow run #{run_id.inspect}" unless run

          list = @events[run_id] ||= []
          previous_len = list.length
          base_seq = run.history_length + 1
          appended = events.each_with_index.map { |entry, idx| build_history_event(entry, base_seq + idx) }
          list.concat(appended)
          @runs[run_id] = run.with(
            history_length: run.history_length + appended.length,
            updated_at: appended.last.recorded_at || run.updated_at
          )
          record_undo { rollback_events_unlocked(run_id, list, previous_len, run) }
          appended
        end

        # @api private
        # @since 0.1.0
        def rollback_events_unlocked(run_id, list, previous_len, previous_run)
          list.slice!(previous_len..-1)
          @runs[run_id] = previous_run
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
