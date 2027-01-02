# frozen_string_literal: true

require "json"
require "time"

module Mankai
  module Jobs
    module SQL
      # Inspecting and managing jobs and queues: pausing queues, retrying or discarding failed
      # jobs, deleting finished ones, and counts. Backs the admin methods of SQL::Backend.
      #
      # @api private
      # @since 0.1.0
      class Admin
        # Job states that have their own table.
        #
        # @api private
        # @since 0.1.0
        EXECUTION_TABLES = %i[ready scheduled claimed blocked failed].freeze

        # @param store [Store] dispatches retried jobs and releases concurrency slots
        #
        # @api private
        # @since 0.1.0
        def initialize(database:, store:)
          @database = database
          @store = store
        end

        # @api private
        # @since 0.1.0
        def pause(queue)
          table(:pauses).insert(queue: queue.to_s, created_at: @database.now)
        rescue Sequel::UniqueConstraintViolation
          nil
        end

        # @api private
        # @since 0.1.0
        def resume(queue)
          resumed = table(:pauses).where(queue: queue.to_s).delete
          # The queue's waiting jobs are claimable again, but no row became ready to signal it.
          @store.wake([queue.to_s]) if resumed.positive?
          resumed
        end

        # @return [Array<Hash>] failed jobs with their error, newest first
        #
        # @api private
        # @since 0.1.0
        def failed_jobs(limit: 100)
          records = @database.tables[:records]
          failed = @database.tables[:failed]
          table(:failed).join(records, id: :job_id)
            .select_all(records).select_append(Sequel[failed][:error])
            .reverse(Sequel[failed][:id]).limit(limit).all
            .map { |row| @database.normalize_row(row).merge(error: JSON.parse(row[:error])) }
        end

        # Dispatches failed jobs again (as if newly enqueued, keeping their attempt count).
        #
        # @param job_ids [Array<String, Integer>] job ids (the UUIDs `job(id)` takes and
        #   `failed_jobs` returns as :uuid), or record ids (Integers, :id in `failed_jobs`)
        # @return [Integer] how many jobs were retried
        #
        # @api private
        # @since 0.1.0
        def retry_failed(job_ids)
          @database.transaction do
            ids = locked_failed_record_ids(job_ids)
            next 0 if ids.empty?

            table(:failed).where(job_id: ids).delete
            table(:records).where(id: ids).update(scheduled_at: nil, semaphore_id: nil, updated_at: @database.now)
            @store.dispatch(table(:records).where(id: ids).all.map { |row| @database.record(row) })
            ids.size
          end
        end

        # Deletes failed jobs.
        #
        # @param job_ids [Array<String, Integer>] as for #retry_failed
        # @return [Integer] how many jobs were deleted
        #
        # @api private
        # @since 0.1.0
        def discard_failed(job_ids)
          @database.transaction do
            ids = locked_failed_record_ids(job_ids)
            next 0 if ids.empty?

            table(:records).where(id: ids).delete
          end
        end

        # Deletes finished jobs (and recurring run markers for deleted jobs) in batches.
        #
        # @param queue [String, nil] only this queue
        # @param excluding_queues [Array<String>] skip these queues
        # @return [Integer] how many job records were deleted
        #
        # @api private
        # @since 0.1.0
        def clear_finished(older_than:, queue: nil, excluding_queues: [], batch_size: 500)
          cutoff = @database.to_utc(older_than)
          # Frees the keys of rows whose unique period ended, so the scope below can delete them.
          @store.release_unique_keys(batch_size: batch_size)
          total = delete_finished(cutoff, queues: {queue: queue, excluding_queues: excluding_queues},
            batch_size: batch_size)
          prune_recurring_runs(cutoff)
          total
        end

        # Deletes failed jobs (and recurring run markers for deleted jobs) in batches, by when
        # they last failed.
        #
        # @param queue [String, nil] only this queue
        # @param excluding_queues [Array<String>] skip these queues
        # @return [Integer] how many job records were deleted
        #
        # @api private
        # @since 0.2.0
        def clear_failed(older_than:, queue: nil, excluding_queues: [], batch_size: 500)
          cutoff = @database.to_utc(older_than)
          total = delete_failed(cutoff, queues: {queue: queue, excluding_queues: excluding_queues},
            batch_size: batch_size)
          prune_recurring_runs(cutoff)
          total
        end

        # Deletes jobs older than their queue's retention for their state.
        #
        # @param retention [Hash] the `retention` option, as Retention.normalize accepts it; "*"
        #   covers every queue not listed
        # @return [Integer] how many job records were deleted
        #
        # @api private
        # @since 0.1.0
        def apply_retention(retention, batch_size: 500)
          retention = Retention.normalize(retention)
          @store.release_unique_keys(batch_size: batch_size)
          current = @database.now
          deleted = delete_per_state(retention, current, batch_size)
          cutoff = recurring_retention_cutoff(retention, current)
          prune_recurring_runs(cutoff) if cutoff
          total = deleted.values.sum
          @database.event(:apply_retention, size: total, **deleted) if total.positive?
          total
        end

        # One job, by id, whatever its state.
        #
        # @return [Hash, nil] {id:, job:, queue:, priority:, state:, attempts:, args:, metadata:,
        #   enqueued_at:, scheduled_at:, finished_at:, output:, error:}; state is one of :ready,
        #   :scheduled, :claimed, :blocked, :failed, :succeeded, :discarded
        #
        # @api private
        # @since 0.1.0
        def job(id) # rubocop:disable Metrics/AbcSize
          row = table(:records).where(uuid: id.to_s).first
          return unless row

          record = @database.record(row)
          failed = table(:failed).where(job_id: record.id).first
          {
            id: record.uuid, job: record.job, queue: record.queue, priority: record.priority,
            state: state_of(record, failed), attempts: record.attempts,
            args: JSON.parse(record.args), metadata: JSON.parse(record.metadata || "{}"),
            enqueued_at: record.enqueued_at, scheduled_at: record.scheduled_at, finished_at: record.finished_at,
            output: record.output && JSON.parse(record.output),
            error: failed && JSON.parse(failed[:error])
          }
        end

        # Queues with ready jobs, or paused.
        #
        # @return [Array<Hash>] {name:, size:, latency:, paused:}; latency is how long (seconds)
        #   the oldest ready job has waited
        #
        # @api private
        # @since 0.1.0
        def queues
          current = @database.now
          paused = @store.paused_queues
          rows = table(:ready).group_and_count(:queue).select_append { min(:created_at).as(:oldest) }.all
          found = rows.map do |row|
            {name: row[:queue], size: row[:count], latency: latency(row[:oldest], current),
             paused: paused.include?(row[:queue])}
          end
          idle = paused - found.map { |queue| queue[:name] }
          found.concat(idle.map { |queue| {name: queue, size: 0, latency: 0, paused: true} })
          found.sort_by { |queue| queue[:name] }
        end

        # Deletes the ready jobs of a queue, releasing their concurrency slots.
        #
        # @return [Integer] how many jobs were deleted
        #
        # @api private
        # @since 0.1.0
        def clear_queue(queue, batch_size: 500)
          total = 0
          loop do
            deleted = clear_queue_batch(queue.to_s, batch_size)
            break if deleted.zero?

            total += deleted
          end
          total
        end

        # @return [Hash{Symbol => Integer}] how many jobs are in each state
        #
        # @api private
        # @since 0.1.0
        def counts
          EXECUTION_TABLES.to_h { |name| [name, table(name).count] }
            .merge(finished: table(:records).exclude(finished_at: nil).count)
        end

        private

        # @api private
        # @since 0.3.0
        def clear_queue_batch(queue, batch_size)
          deleted, released = delete_ready_batch(queue, batch_size)
          release_batch_concurrency(released)
          deleted
        end

        # @api private
        # @since 0.3.0
        def delete_ready_batch(queue, batch_size)
          @database.transaction do
            ready_rows = locked_ready_batch(queue, batch_size)
            next [0, []] if ready_rows.empty?

            records = table(:records).where(id: ready_rows.map { |row| row[:job_id] }).all
              .map { |row| @database.record(row) }
            table(:ready).where(id: ready_rows.map { |row| row[:id] }).delete
            count = table(:records).where(id: records.map(&:id)).delete
            [count, count.positive? ? records : []]
          end
        end

        # @api private
        # @since 0.3.0
        def release_batch_concurrency(records)
          records.select(&:concurrency_limited?)
            .sort_by { |record| [record.concurrency_key, record.id] }
            .each { |record| @store.release_concurrency(record) }
        end

        # @api private
        # @since 0.3.0
        def locked_ready_batch(queue, batch_size)
          @database.skip_locked(
            table(:ready).where(queue: queue).order(:id).limit(batch_size).select(:id, :job_id)
          ).all
        end

        # {succeeded: n, discarded: n, failed: n}: deletions per state, applying each queue's
        # retention, then "*" to the queues not listed.
        #
        # @api private
        # @since 0.2.0
        def delete_per_state(retention, now, batch_size)
          named = retention.keys - ["*"]
          deleted = Retention::STATES.to_h { |state| [state, 0] }
          retention.each do |queue, states|
            queues = queue == "*" ? {excluding_queues: named} : {queue: queue}
            states.each do |state, seconds|
              next unless seconds

              deleted[state] += delete_state(state, now - seconds, queues: queues, batch_size: batch_size)
            end
          end
          deleted
        end

        # @api private
        # @since 0.2.0
        def delete_state(state, older_than, queues:, batch_size:)
          if state == :failed
            delete_failed(older_than, queues: queues, batch_size: batch_size)
          else
            delete_finished(older_than, queues: queues, outcome: state, batch_size: batch_size)
          end
        end

        # @api private
        # @since 0.2.0
        def delete_finished(older_than, queues:, batch_size:, outcome: nil)
          scope = finished_before(older_than)
          scope = scope.where(outcome: outcome.to_s) if outcome
          delete_records(in_queues(scope, :queue, **queues), :id, batch_size)
        end

        # @api private
        # @since 0.2.0
        def delete_failed(older_than, queues:, batch_size:)
          delete_records(failed_before(older_than, **queues), Sequel[@database.tables[:failed]][:job_id], batch_size)
        end

        # Deletes the records whose ids `id` selects from `scope`, a batch at a time; their rows in
        # execution tables cascade.
        #
        # @api private
        # @since 0.2.0
        def delete_records(scope, id, batch_size)
          total = 0
          loop do
            ids = scope.limit(batch_size).select_map(id)
            break if ids.empty?

            total += table(:records).where(id: ids).delete
          end
          total
        end

        # Deletes orphaned recurring run markers older than `cutoff`, including rows whose job_id
        # became NULL when their record was deleted.
        #
        # @api private
        # @since 0.2.0
        def prune_recurring_runs(cutoff)
          orphaned = Sequel.|({job_id: nil}, Sequel.~(job_id: table(:records).select(:id)))
          table(:recurring_runs).where(Sequel[:run_at] < cutoff).where(orphaned).delete
        end

        # @api private
        # @since 0.3.0
        def recurring_retention_cutoff(retention, now)
          max_seconds = retention.values.flat_map(&:values).compact.max
          max_seconds ? now - max_seconds : nil
        end

        # Records finished before `older_than`, except those still holding a unique key: a
        # succeeded job with a unique period keeps its row until the period ends.
        #
        # @api private
        # @since 0.1.0
        def finished_before(older_than)
          scope = table(:records).where(Sequel[:finished_at] < older_than)
          @store.unique_keys? ? scope.where(unique_key: nil) : scope
        end

        # Failed rows that failed before `older_than`, oldest first, joined to their records for
        # the queue. Failed ids grow with created_at, so walking the primary key reaches old rows
        # first.
        #
        # @api private
        # @since 0.2.0
        def failed_before(older_than, queue: nil, excluding_queues: [])
          failed = @database.tables[:failed]
          records = @database.tables[:records]
          scope = table(:failed).join(records, id: :job_id)
            .where(Sequel[failed][:created_at] < older_than).order(Sequel[failed][:id])
          in_queues(scope, Sequel[records][:queue], queue: queue, excluding_queues: excluding_queues)
        end

        # @api private
        # @since 0.2.0
        def in_queues(scope, column, queue: nil, excluding_queues: [])
          scope = scope.where(column => queue.to_s) if queue
          excluding_queues.any? ? scope.exclude(column => excluding_queues.map(&:to_s)) : scope
        end

        # Locks and returns record ids of failed jobs among `job_ids` inside a transaction.
        #
        # @api private
        # @since 0.3.0
        def locked_failed_record_ids(job_ids)
          uuids, record_ids = Array(job_ids).partition { |id| id.is_a?(String) }
          record_ids += table(:records).where(uuid: uuids).select_map(:id) if uuids.any?
          return [] if record_ids.empty?

          @database.skip_locked(
            table(:failed).where(job_id: record_ids).order(:job_id).select(:job_id)
          ).select_map(:job_id)
        end

        # @api private
        # @since 0.1.0
        def state_of(record, failed)
          return record.outcome.to_sym if record.finished_at
          return :failed if failed

          %i[claimed ready scheduled blocked].find { |state| table(state).where(job_id: record.id).any? } || :unknown
        end

        # Seconds since `oldest` (normalized via the database's timezone configuration).
        #
        # @api private
        # @since 0.1.0
        def latency(oldest, now)
          oldest = @database.normalize_time(oldest)
          oldest ? (now - oldest).clamp(0, nil) : 0
        end

        # @api private
        # @since 0.1.0
        def table(name)
          @database.table(name)
        end
      end
    end
  end
end
