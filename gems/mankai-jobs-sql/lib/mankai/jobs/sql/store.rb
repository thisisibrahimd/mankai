# frozen_string_literal: true

require "forwardable"
require "json"

module Mankai
  module Jobs
    module SQL
      # The job state machine of mankai-jobs-sql: enqueuing, claiming, finishing and dispatching
      # jobs. Processes and the backend call this, and the classes it hands out for the rest:
      # #processes (the process registry), #admin (inspecting and managing jobs and queues) and
      # #recurring_tasks (recurring tasks added at runtime).
      #
      # A job's state is the execution table its row is in (ready, scheduled, claimed, blocked,
      # failed), or finished_at on the record. Moving a job is "delete from one, insert into
      # another" inside a transaction, which keeps the table workers poll small.
      #
      # @api private
      # @since 0.1.0
      class Store
        extend Forwardable

        # What to do when enqueuing while the caller has a transaction open on the same database.
        #
        # @api private
        # @since 0.1.0
        IN_TRANSACTION_MODES = %i[join after_commit raise].freeze

        # Sentinel distinguishing an omitted process_id from an explicit nil (orphaned claims).
        #
        # @api private
        # @since 0.3.0
        UNSPECIFIED = Object.new.freeze
        private_constant :UNSPECIFIED

        # @api private
        # @since 0.1.0
        attr_reader :database, :semaphores, :processes, :admin, :recurring_tasks

        # @api private
        # @since 0.3.0
        attr_reader :in_transaction

        def_delegators :database, :db, :tables, :clock, :instrumenter, :table, :transaction

        # Decides what happens to a job whose process died while running it: called with the
        # envelope and the error to record, returns the Outcome to apply. This default fails the
        # job; the backend factory passes Runner#recover, which applies the job's retry rules.
        #
        # @api private
        # @since 0.1.0
        FAIL_LOST = ->(envelope, error) { Outcome.failed(envelope, ErrorInfo.from_exception(error)) }

        # @param instrumenter [Mankai::Jobs::Instrumenter] receives "mankai.jobs.sql.*" events
        # @param rescuer [#call] see FAIL_LOST
        # @param wakeup [Wakeup::Mechanism] signalled whenever jobs become ready
        #
        # @api private
        # @since 0.1.0
        def initialize(db:, tables: Tables.new, clock: -> { Time.now.utc }, preserve_finished: true,
                       in_transaction: :join, instrumenter: Instrumenter::NULL, rescuer: FAIL_LOST,
                       wakeup: Wakeup::NONE)
          unless IN_TRANSACTION_MODES.include?(in_transaction)
            raise ConfigurationError, "in_transaction must be one of #{IN_TRANSACTION_MODES.inspect}"
          end

          @database = Database.new(db: db, tables: tables, clock: clock, instrumenter: instrumenter)
          @preserve_finished = preserve_finished
          @rescuer = rescuer
          @wakeup = wakeup
          @unique_keys_mutex = Mutex.new
          @unique_keys = false
          @in_transaction = in_transaction
          @semaphores = Semaphores.new(db: db, table: tables[:semaphores], clock: clock)
          @processes = ProcessRegistry.new(database: database, store: self)
          @admin = Admin.new(database: database, store: self)
          @recurring_tasks = RecurringTasks.new(database: database)
        end

        # -- Enqueuing ----------------------------------------------------------------------------

        # Stores envelopes and makes each ready, scheduled or blocked.
        #
        # If the caller already has a transaction open on this database:
        # - :join (default): the jobs commit or roll back with the caller's transaction
        # - :after_commit: the jobs are written after the caller's transaction commits (and are
        #   lost if the process dies in between)
        # - :raise: raise, to catch code that would silently depend on either behaviour
        #
        # A unique job whose key is taken is not stored; it comes back as a Unique::Duplicate.
        # (With :after_commit, duplicates are found only after the commit, and dropped silently.)
        #
        # @api private
        # @since 0.1.0
        def push_many(envelopes)
          return envelopes if envelopes.empty?

          if db.in_transaction?
            case @in_transaction
            when :raise
              raise Error, "enqueuing inside an open transaction (in_transaction: :raise)"
            when :after_commit
              db.after_commit { write(envelopes) }
              return envelopes
            end
          end

          _, duplicates = write(envelopes)
          envelopes.map do |envelope|
            if duplicates.key?(envelope.id)
              Unique::Duplicate.new(envelope: envelope,
                existing_id: duplicates[envelope.id])
            else
              envelope
            end
          end
        end

        # Stores a recurring task's job unless that task already ran for run_at.
        #
        # @return [Boolean] false if another scheduler already enqueued this run
        #
        # @api private
        # @since 0.1.0
        def push_recurring(envelope, task_key:, run_at:)
          run_at = @database.to_utc(run_at)
          enqueued = transaction do
            job_ids, = write([envelope])
            job_id = job_ids.first
            next false unless job_id

            table(:recurring_runs).insert(task_key: task_key, run_at: run_at, job_id: job_id, created_at: now)
            true
          end
          event(:enqueue_recurring, task: task_key, run_at: run_at, enqueued: enqueued)
          enqueued
        rescue Sequel::UniqueConstraintViolation
          event(:enqueue_recurring, task: task_key, run_at: run_at, enqueued: false)
          false
        end

        # -- Claiming and finishing ---------------------------------------------------------------

        # Claims up to `limit` ready jobs for a worker process, in queue order, then priority.
        #
        # `queues` entries are exact names, prefixes ending in "*", or "*" for all queues.
        # Paused queues are skipped.
        #
        # @return [Array<Record>] claimed job records
        #
        # @api private
        # @since 0.1.0
        def claim(queues, limit, process_id)
          return [] if limit <= 0

          claimed = []
          ready_datasets(queues).each do |dataset|
            break if limit <= 0

            batch = claim_from(dataset, limit, process_id)
            limit -= batch.size
            claimed.concat(batch)
          end
          return [] if claimed.empty?

          event(:claim, process_id: process_id, size: claimed.size)
          claimed_records(claimed, process_id)
        end

        # Records how a claimed job ended. Only the holder of the claim can finish a job: if the
        # claim is gone (released, stolen, or failed by another process), this does nothing.
        #
        # @param record [Record] the job record, as returned by #claim
        # @param outcome [Mankai::Jobs::Outcome]
        # @param process_id [Integer, nil] expected owner process id; defaults to record.process_id
        # @param claim_id [Integer, nil] expected jobs_claimed id; defaults to record.claim_id
        # @return [Boolean] whether this call finished the job
        #
        # @api private
        # @since 0.1.0
        def finish(record, outcome, process_id: UNSPECIFIED, claim_id: nil)
          finished = transaction do
            deleted = claim_scope(record, process_id: process_id, claim_id: claim_id).delete
            next false if deleted.zero?

            apply_outcome(record, outcome)
            true
          end

          # Outside the transaction above, so a failure here cannot undo a finished job.
          release_concurrency(record) if finished
          finished
        end

        # Runs a transactional job (the block, which returns its Outcome) and, if it succeeded,
        # marks it finished in the same transaction, so the job's own writes on this database and
        # its completion commit together. Anything else rolls the job's writes back and leaves
        # the claim for the caller to finish with #finish.
        #
        # @param record [Record] the job record, as returned by #claim
        # @param process_id [Integer, nil] expected owner process id; defaults to record.process_id
        # @param claim_id [Integer, nil] expected jobs_claimed id; defaults to record.claim_id
        # @return [Array(Outcome, Boolean)] the outcome (or nil if claim was already lost), and
        #   whether the job was finished here
        #
        # @api private
        # @since 0.1.0
        def finish_within_transaction(record, process_id: UNSPECIFIED, claim_id: nil)
          outcome = nil
          # Never retried: the block runs the job.
          finished = transaction(retriable: false) do
            scope = claim_scope(record, process_id: process_id, claim_id: claim_id)
            raise Sequel::Rollback unless scope.any?

            outcome = yield
            raise Sequel::Rollback unless outcome.succeeded?

            # Atomic locking delete verifies ownership against current committed state even under
            # REPEATABLE READ; undo the run if the claim was lost or stolen during yield.
            raise Sequel::Rollback if scope.delete.zero?

            apply_outcome(record, outcome)
            true
          end

          release_concurrency(record) if finished
          [outcome, finished == true]
        end

        # Puts a process's claimed jobs back in ready, keeping their concurrency slots. Used when a
        # process stops gracefully; the jobs will run again.
        #
        # @return [Integer] how many jobs were released
        #
        # @api private
        # @since 0.1.0
        def release_claims(process_id)
          released = table(:claimed).where(process_id: process_id).select_map(%i[id job_id]).count do |claim_id, job_id|
            release_claim(claim_id, job_id, process_id)
          end
          event(:release_claims, process_id: process_id, size: released) if released.positive?
          released
        end

        # Finishes claimed jobs of processes that died without releasing them, with the outcome
        # the rescuer decides. These errors are recorded by another process; the job's own code
        # never sees them.
        #
        # @param scope [Sequel::Dataset] claimed rows to rescue
        # @return [Integer] how many jobs were finished
        #
        # @api private
        # @since 0.1.0
        def rescue_claims(scope, error)
          outcomes = scope.select_map(%i[id job_id process_id]).filter_map do |claim_id, job_id, process_id|
            next unless table(:claimed).where(id: claim_id, job_id: job_id, process_id: process_id).any?

            record = find_record(job_id)
            next unless record

            outcome = @rescuer.call(record.to_envelope, error)
            outcome if finish(record, outcome, process_id: process_id, claim_id: claim_id)
          end
          report_rescued(outcomes, error)
          outcomes.size
        end

        # @param uuids [Array<String>, nil] only the claims on these jobs (envelope ids), such as
        #   hung runs; nil for every claim the process holds
        #
        # @api private
        # @since 0.1.0
        def rescue_claims_of(process_id, error, uuids: nil)
          scope = table(:claimed).where(process_id: process_id)
          scope = scope.where(job_id: table(:records).where(uuid: uuids).select(:id)) if uuids
          rescue_claims(scope, error)
        end

        # Rescues claims whose process row no longer exists.
        #
        # @api private
        # @since 0.1.0
        def rescue_orphaned_claims
          live = table(:processes).select(:id)
          orphans = table(:claimed).where(Sequel.|({process_id: nil}, Sequel.~(process_id: live)))
          rescue_claims(orphans, ProcessMissingError.new("claimed by a process that no longer exists"))
        end

        # -- Dispatching scheduled and blocked jobs -----------------------------------------------

        # Moves due scheduled jobs to ready (or blocked).
        #
        # @return [Integer] how many jobs were dispatched
        #
        # @api private
        # @since 0.1.0
        def dispatch_scheduled(batch_size: 500) # rubocop:disable Metrics/AbcSize
          transaction do
            current = now
            rows = skip_locked(
              table(:scheduled).where(Sequel[:scheduled_at] <= current)
                .order(:scheduled_at, :priority, :job_id).limit(batch_size).select(:id, :job_id)
            ).all
            next 0 if rows.empty?

            table(:scheduled).where(id: rows.map { |row| row[:id] }).delete
            dispatch_due(records(table(:records).where(id: rows.map { |row| row[:job_id] })), now: current)
            rows.size
          end.tap { |size| event(:dispatch_scheduled, size: size) if size.positive? }
        end

        # Moves the next blocked job for a key to ready, if a slot is free.
        #
        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def unblock_next(concurrency_key)
          transaction do
            blocked = skip_locked(
              table(:blocked).where(concurrency_key: concurrency_key).order(:priority, :job_id).limit(1)
            ).first
            next false unless blocked

            record = find_record(blocked[:job_id])
            semaphore_id = acquire_slot(record)
            next false unless semaphore_id

            table(:records).where(id: record.id).update(semaphore_id: semaphore_id, updated_at: now)
            table(:blocked).where(id: blocked[:id]).delete
            make_ready([record], now)
            true
          end
        end

        # Safety net for lost releases: deletes expired semaphores and retries keys whose blocked
        # jobs have waited past their expiry.
        #
        # @return [Integer] how many jobs were unblocked
        #
        # @api private
        # @since 0.1.0
        def concurrency_maintenance
          expired_keys = semaphores.delete_expired_keys
          candidate_keys = (expired_keys + expired_blocked_keys + unblockable_blocked_keys).uniq
          unblocked = 0
          candidate_keys.each do |key|
            unblocked += 1 while unblock_next(key)
          end
          unblocked
        end

        # Frees the unique keys of succeeded jobs whose unique period has ended. Rows of jobs that
        # are not preserved are deleted then, since #mark_finished kept them only for their key.
        # A key includes its period, so a later job never needs a freed key: this only lets
        # cleanup remove the row. Keys are freed one period after enqueueing, which is never
        # before the period ends.
        #
        # @return [Integer] how many keys were freed
        #
        # @api private
        # @since 0.1.0
        def release_unique_keys(batch_size: 500)
          return 0 unless unique_keys?

          current = now
          held = table(:records).exclude(unique_key: nil).exclude(finished_at: nil)
          freed = 0
          last_id = 0
          loop do
            batch = records(held.where(Sequel[:id] > last_id).order(:id).limit(batch_size)
              .select(:id, :enqueued_at, :unique_key, :unique_period, :preserve_finished))
            break if batch.empty?

            last_id = batch.last.id
            freed += free_unique_keys(batch.select { |record| record.unique_period_over?(current) }, current)
          end
          freed
        end

        # Whether the records table has the unique_key column (from the add_mankai_jobs_controls
        # migration).
        #
        # @api private
        # @since 0.1.0
        def unique_keys?
          # Only a positive answer is kept, so a migration run after boot is noticed.
          return true if @unique_keys_mutex.synchronize { @unique_keys }

          present = db.schema(tables[:records], reload: true).any? { |column, _| column == :unique_key }
          @unique_keys_mutex.synchronize { @unique_keys = true } if present
          present
        end

        # Queues whose jobs are not claimed.
        #
        # @api private
        # @since 0.1.0
        def paused_queues
          table(:pauses).select_order_map(:queue)
        end

        # Puts records into scheduled, ready or blocked. Call inside a transaction.
        #
        # @api private
        # @since 0.1.0
        def dispatch(records, now: self.now)
          due, later = records.partition { |record| record.due?(now) }
          table(:scheduled).multi_insert(later.map { |record|
            record.execution_row(now).merge(scheduled_at: record.scheduled_at)
          })
          dispatch_due(due, now: now)
        end

        # Puts already-due records into ready or blocked. Call inside a transaction.
        #
        # @api private
        # @since 0.3.0
        def dispatch_due(records, now: self.now)
          limited, free = records.partition(&:concurrency_limited?)
          # Sorted so concurrent dispatchers take semaphore row locks in the same order and
          # cannot deadlock each other.
          admitted = limited.sort_by { |record| [record.concurrency_key, record.id] }.select { |record|
            admit_limited(record, now)
          }
          make_ready(free + admitted, now)
        end

        # The only way into ready: inserts the rows and signals the wake-up mechanism once, with
        # the jobs' queues, in the same transaction.
        #
        # @api private
        # @since 0.2.0
        def make_ready(records, now)
          return if records.empty?

          table(:ready).multi_insert(records.map { |record| record.execution_row(now) })
          wake(records.map(&:queue).uniq.sort)
        end

        # Tells idle workers on `queues` that jobs there can be claimed, after the current
        # transaction commits.
        #
        # @param queues [Array<String>] sorted, distinct queue names
        #
        # @api private
        # @since 0.2.0
        def wake(queues)
          @wakeup.signal(db, queues)
        end

        # Frees a finished or deleted job's concurrency slot and unblocks the next job for its key.
        #
        # @api private
        # @since 0.1.0
        def release_concurrency(record)
          return unless record.concurrency_limited?

          if record.semaphore_id
            semaphores.release(
              id: record.semaphore_id, limit: record.concurrency_limit, duration: record.concurrency_duration
            )
          end
          unblock_next(record.concurrency_key)
        end

        private

        def_delegators :database, :now, :event, :skip_locked
        private :now, :event, :skip_locked

        # @api private
        # @since 0.1.0
        def report_rescued(outcomes, error)
          return if outcomes.empty?

          failed = outcomes.count(&:failed?)
          event(:rescue_claims, size: outcomes.size, retried: outcomes.count(&:retry?), failed: failed,
            discarded: outcomes.count(&:discarded?), error: error.class.name)
          event(:fail_claims, size: failed, error: error.class.name) if failed.positive?
        end

        # Clears the key of preserved records and deletes the others.
        #
        # @api private
        # @since 0.1.0
        def free_unique_keys(records, now)
          kept, dropped = records.partition { |record| record.preserve_finished?(@preserve_finished) }
          table(:records).where(id: kept.map(&:id)).update(unique_key: nil, updated_at: now) if kept.any?
          table(:records).where(id: dropped.map(&:id)).delete if dropped.any?
          records.size
        end

        # @api private
        # @since 0.1.0
        def records(dataset)
          dataset.all.map { |row| database.record(row) }
        end

        # @api private
        # @since 0.1.0
        def find_record(id)
          row = table(:records).where(id: id).first
          row && database.record(row)
        end

        # @return [Integer, nil] the semaphore id, or nil if the record's key has no free slot
        #
        # @api private
        # @since 0.1.0
        def acquire_slot(record)
          semaphores.acquire(
            key: record.concurrency_key, limit: record.concurrency_limit, duration: record.concurrency_duration
          )
        end

        # @return [Array(Array<Integer, nil>, Hash)] ids of the stored records in envelope order
        #   (nil for duplicates), and {duplicate envelope id => existing job id}
        #
        # @api private
        # @since 0.1.0
        def write(envelopes) # rubocop:disable Metrics/AbcSize, Metrics/PerceivedComplexity
          transaction do
            current = now
            rows = envelopes.map { |envelope| Records.row(envelope, current) }
            unique, plain = rows.partition { |row| row[:unique_key] }
            # Rows only carry the newer columns they use, so group rows by their columns.
            plain.group_by(&:keys).each_value { |group| table(:records).multi_insert(group) }
            duplicates = insert_unique(unique)

            stored = envelopes.map(&:id) - duplicates.keys
            records = stored.empty? ? [] : records_for_write(stored, envelopes)
            dispatch(records, now: current)
            by_uuid = records.to_h { |record| [record.uuid, record.id] }
            [envelopes.map { |envelope| by_uuid[envelope.id] }, duplicates]
          end
        end

        # Builds records for newly written envelopes, keeping their in-memory UTC timestamps so a
        # host DST spring-forward gap cannot shift scheduled_at on round-trip through an
        # unconfigured Sequel connection.
        #
        # @api private
        # @since 0.3.0
        def records_for_write(stored, envelopes)
          by_id = envelopes.to_h { |envelope| [envelope.id, envelope] }
          table(:records).where(uuid: stored).all.map do |row|
            envelope = by_id[row[:uuid]]
            if envelope
              row = row.merge(
                scheduled_at: @database.to_utc(envelope.scheduled_at),
                enqueued_at: @database.to_utc(envelope.enqueued_at)
              )
            end
            Record.new(row)
          end
        end

        # Inserts rows of unique jobs one by one, skipping those whose key is taken.
        #
        # @return [Hash] {duplicate envelope id => id of the job holding the key}
        #
        # @api private
        # @since 0.1.0
        def insert_unique(rows)
          duplicates = {}
          # In key order, so concurrent batches wait on each other's keys in the same order
          # and cannot deadlock (an insert waits for an uncommitted row with the same key).
          rows.sort_by { |row| row[:unique_key] }.each do |row|
            # A savepoint, so a taken key fails this insert without aborting the transaction.
            db.transaction(savepoint: true) { table(:records).insert(row) }
          rescue Sequel::UniqueConstraintViolation
            duplicates[row[:uuid]] = table(:records).where(unique_key: row[:unique_key]).get(:uuid)
          end
          duplicates
        end

        # Takes a concurrency slot for a limited job, or else discards or blocks it.
        #
        # @return [Boolean] whether the job got a slot and can be made ready
        #
        # @api private
        # @since 0.1.0
        def admit_limited(record, now)
          semaphore_id = acquire_slot(record)

          if semaphore_id
            table(:records).where(id: record.id).update(semaphore_id: semaphore_id, updated_at: now)
            true
          elsif record.discard_on_conflict?
            mark_finished(record, :discarded, now)
            false
          else
            table(:blocked).insert(
              record.execution_row(now).merge(
                concurrency_key: record.concurrency_key, expires_at: now + record.concurrency_duration
              )
            )
            false
          end
        end

        # @api private
        # @since 0.1.0
        def apply_outcome(record, outcome)
          current = now
          case outcome.status
          when :succeeded, :discarded
            mark_finished(record, outcome.status, current, output: outcome.output)
          when :retry then schedule_retry(record, outcome, current)
          when :failed then record_failure(record, outcome, current)
          else raise Error, "unknown outcome status #{outcome.status.inspect}"
          end
        end

        # @api private
        # @since 0.1.0
        def schedule_retry(record, outcome, now)
          retry_at = @database.to_utc(outcome.retry_at)
          table(:records).where(id: record.id).update(
            attempts: Sequel[:attempts] + (outcome.counts_attempt? ? 1 : 0), scheduled_at: retry_at,
            semaphore_id: nil, updated_at: now, **metadata_update(outcome)
          )
          table(:scheduled).insert(record.execution_row(now).merge(scheduled_at: retry_at))
        end

        # @api private
        # @since 0.1.0
        def record_failure(record, outcome, now)
          table(:records).where(id: record.id).update(
            attempts: Sequel[:attempts] + 1, updated_at: now,
            **metadata_update(outcome), **record.unique_release(:failed)
          )
          table(:failed).insert(job_id: record.id, error: Records.error_json(outcome.error), created_at: now)
        end

        # @api private
        # @since 0.1.0
        def metadata_update(outcome)
          outcome.metadata ? {metadata: Records.safe_json(outcome.metadata)} : {}
        end

        # @api private
        # @since 0.1.0
        def mark_finished(record, status, now, output: nil)
          # A job that keeps its unique key keeps its row until the period ends, even if not
          # preserved: see #release_unique_keys.
          unless record.preserve_finished?(@preserve_finished) || record.keeps_unique_key?(status)
            table(:records).where(id: record.id).delete
            return
          end

          table(:records).where(id: record.id).update(
            attempts: Sequel[:attempts] + 1, finished_at: now, outcome: status.to_s, updated_at: now,
            **output_update(record, output), **record.unique_release(status)
          )
        end

        # Recorded output, unless it is too large or cannot be encoded as JSON.
        #
        # @api private
        # @since 0.1.0
        def output_update(record, output)
          return {} if output.nil?

          json = JSON.generate(output)
          unless Records.valid_utf8_json?(json)
            event(:output_dropped, job: record.job, id: record.uuid, bytes: nil)
            return {}
          end
          return {output: json} if json.bytesize <= Records::MAX_BYTES

          event(:output_dropped, job: record.job, id: record.uuid, bytes: json.bytesize)
          {}
        rescue StandardError, SystemStackError
          event(:output_dropped, job: record.job, id: record.uuid, bytes: nil)
          {}
        end

        # Keeps claim order (queue order, then priority) and attaches claim ownership metadata.
        #
        # @api private
        # @since 0.3.0
        def claimed_records(claimed, process_id)
          claim_ids = claimed.to_h
          position = claimed.each_with_index.to_h { |(job_id, _), index| [job_id, index] }
          table(:records).where(id: claim_ids.keys).all
            .map { |row| database.record(row, claim_id: claim_ids.fetch(row[:id]), process_id: process_id) }
            .sort_by { |record| position.fetch(record.id) }
        end

        # @api private
        # @since 0.1.0
        def claim_from(dataset, limit, process_id)
          transaction do
            rows = skip_locked(dataset.order(:priority, :job_id).limit(limit).select(:id, :job_id)).all
            next [] if rows.empty?

            claimed = insert_claims(rows.map { |row| row[:job_id] }, process_id)
            table(:ready).where(id: rows.map { |row| row[:id] }).delete
            claimed
          end
        end

        # @api private
        # @since 0.3.0
        def insert_claims(job_ids, process_id)
          current = now
          rows = job_ids.map { |job_id| {job_id: job_id, process_id: process_id, created_at: current} }
          table(:claimed).multi_insert(rows)
          claim_ids = table(:claimed).where(job_id: job_ids, process_id: process_id).select_hash(:job_id, :id)
          job_ids.map { |job_id| [job_id, claim_ids.fetch(job_id)] }
        end

        # Scopes a jobs_claimed query to the specific job, claim id, and process id.
        #
        # @api private
        # @since 0.3.0
        def claim_scope(record, process_id: UNSPECIFIED, claim_id: nil)
          scope = table(:claimed).where(job_id: record.id)
          effective_claim_id = claim_id.nil? ? record.claim_id : claim_id
          scope = scope.where(id: effective_claim_id) unless effective_claim_id.nil?

          if process_id.equal?(UNSPECIFIED)
            scope = scope.where(process_id: record.process_id) unless record.process_id.nil?
          else
            scope = scope.where(process_id: process_id)
          end
          scope
        end

        # @api private
        # @since 0.3.0
        def release_claim(claim_id, job_id, process_id)
          transaction do
            next false if table(:claimed).where(id: claim_id, job_id: job_id, process_id: process_id).delete.zero?

            record = find_record(job_id)
            next false unless record

            make_ready([record], now)
            true
          end
        end

        # One dataset per queue pattern, in declared pattern order, preserving global priority
        # order across wildcards even when unrelated queues are paused.
        #
        # @api private
        # @since 0.1.0
        def ready_datasets(queues)
          ready = table(:ready)
          patterns = Array(queues).map(&:to_s)
          patterns = ["*"] if patterns.empty?
          paused = paused_queues
          return [ready] if patterns == ["*"] && paused.empty?

          datasets_for_patterns(ready, patterns, paused)
        end

        # @api private
        # @since 0.3.0
        def datasets_for_patterns(ready, patterns, paused)
          excluded_queues = paused.dup
          excluded_prefixes = []
          datasets = []

          patterns.each do |pattern|
            dataset = dataset_for_pattern(ready, pattern, excluded_queues, excluded_prefixes)
            datasets << dataset if dataset
            break if pattern == "*"
          end
          datasets
        end

        # @api private
        # @since 0.3.0
        def dataset_for_pattern(ready, pattern, excluded_queues, excluded_prefixes)
          return exclude_covered(ready, excluded_queues, excluded_prefixes) if pattern == "*"
          if pattern.end_with?("*")
            return prefix_dataset(ready, pattern.delete_suffix("*"), excluded_queues, excluded_prefixes)
          end
          return nil if covered_queue?(pattern, excluded_queues, excluded_prefixes)

          excluded_queues << pattern
          ready.where(queue: pattern)
        end

        # @api private
        # @since 0.3.0
        def prefix_dataset(ready, prefix, excluded_queues, excluded_prefixes)
          return nil if excluded_prefixes.any? { |seen| prefix.start_with?(seen) }

          scope = ready.where(Sequel.like(:queue, "#{ready.escape_like(prefix)}%"))
          scope = exclude_covered(scope, excluded_queues, excluded_prefixes)
          excluded_prefixes << prefix
          scope
        end

        # @api private
        # @since 0.3.0
        def covered_queue?(queue, excluded_queues, excluded_prefixes)
          excluded_queues.include?(queue) || excluded_prefixes.any? { |seen| queue.start_with?(seen) }
        end

        # @api private
        # @since 0.3.0
        def exclude_covered(dataset, excluded_queues, excluded_prefixes)
          scope = excluded_queues.empty? ? dataset : dataset.exclude(queue: excluded_queues)
          return scope if excluded_prefixes.empty?

          conditions = excluded_prefixes.map { |prefix| Sequel.like(:queue, "#{dataset.escape_like(prefix)}%") }
          scope.exclude(Sequel.|(*conditions))
        end

        # @api private
        # @since 0.3.0
        def expired_blocked_keys
          table(:blocked).where(Sequel[:expires_at] < now).distinct.select_map(:concurrency_key)
        end

        # @api private
        # @since 0.3.0
        def unblockable_blocked_keys
          blocked = @database.tables[:blocked]
          sems = @database.tables[:semaphores]
          table(:blocked)
            .left_join(sems, key: :concurrency_key)
            .where(Sequel.|({Sequel[sems][:id] => nil}, Sequel[sems][:value] > 0))
            .distinct
            .select_map(Sequel[blocked][:concurrency_key])
        end
      end
    end
  end
end
