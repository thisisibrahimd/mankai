# frozen_string_literal: true

require "json"

module Mankai
  module Jobs
    module SQL
      # A row of the job records table, and what the store asks of it: its locks, the row for an
      # execution table, and the envelope it was stored from.
      #
      # Columns added by later migrations (unique_key, unique_period, preserve_finished, output)
      # read as nil on databases without them.
      #
      # @api private
      # @since 0.1.0
      class Record
        # @api private
        # @since 0.1.0
        COLUMNS = %i[
          id uuid job args queue priority attempts scheduled_at enqueued_at finished_at outcome metadata
          semaphore_id concurrency_key concurrency_limit concurrency_duration concurrency_on_conflict
          unique_key unique_period preserve_finished output
        ].freeze

        COLUMNS.each do |column|
          # @api private
          # @since 0.1.0
          define_method(column) { @row[column] }
        end

        # @api private
        # @since 0.3.0
        attr_reader :claim_id, :process_id

        # @param row [Hash] as read from the records table
        # @param claim_id [Integer, nil] id of the jobs_claimed row when returned by Store#claim
        # @param process_id [Integer, nil] owner process id when returned by Store#claim
        #
        # @api private
        # @since 0.1.0
        def initialize(row, claim_id: nil, process_id: nil)
          @row = row.dup.freeze
          @claim_id = claim_id
          @process_id = process_id
          freeze
        end

        # @api private
        # @since 0.1.0
        def due?(now)
          scheduled_at.nil? || scheduled_at <= now
        end

        # @api private
        # @since 0.1.0
        def concurrency_limited?
          !concurrency_key.nil?
        end

        # @return [Boolean] whether a job that finds no free slot is discarded (else it waits)
        #
        # @api private
        # @since 0.1.0
        def discard_on_conflict?
          concurrency_on_conflict == "discard"
        end

        # @return [Concurrency::Lock, nil]
        #
        # @api private
        # @since 0.1.0
        def concurrency_lock
          return unless concurrency_limited?

          Concurrency::Lock.new(
            key: concurrency_key, limit: concurrency_limit, duration: concurrency_duration,
            on_conflict: concurrency_on_conflict.to_sym
          )
        end

        # @return [Unique::Lock, nil]
        #
        # @api private
        # @since 0.1.0
        def unique_lock
          return unless unique_key

          Unique::Lock.new(key: unique_key, period: unique_period)
        end

        # The column update that frees the unique key, if a job ending with `status` frees it.
        #
        # @api private
        # @since 0.1.0
        def unique_release(status)
          unique_key && !keeps_unique_key?(status) ? {unique_key: nil} : {}
        end

        # Whether a job ending with `status` keeps its unique key: a succeeded job with a period
        # does, until the period ends.
        #
        # @api private
        # @since 0.1.0
        def keeps_unique_key?(status)
          lock = unique_lock
          !lock.nil? && !lock.released_by?(status)
        end

        # Whether a key kept after success can be freed: one period after enqueueing, which is
        # never before the period ends.
        #
        # @api private
        # @since 0.1.0
        def unique_period_over?(now)
          unique_period.nil? || enqueued_at + unique_period <= now
        end

        # @param default [Boolean] the backend's preserve_finished option
        #
        # @api private
        # @since 0.1.0
        def preserve_finished?(default)
          preserve_finished.nil? ? default : preserve_finished
        end

        # @return [Hash] a row for the ready, scheduled, claimed or blocked table
        #
        # @api private
        # @since 0.1.0
        def execution_row(now)
          {job_id: id, queue: queue, priority: priority, created_at: now}
        end

        # @return [Envelope] the envelope this record was stored from
        #
        # @api private
        # @since 0.1.0
        def to_envelope
          Envelope.new(
            id: uuid, job: job, args: JSON.parse(args), queue: queue, priority: priority,
            scheduled_at: scheduled_at, attempts: attempts, enqueued_at: enqueued_at,
            concurrency: concurrency_lock, metadata: JSON.parse(metadata || "{}"), unique: unique_lock,
            preserve_finished: preserve_finished
          )
        end
      end
    end
  end
end
