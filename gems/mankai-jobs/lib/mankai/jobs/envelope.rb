# frozen_string_literal: true

module Mankai
  module Jobs
    # A request to run a job, as handed to and stored by a backend.
    #
    # - `id`: a unique job id (`job_` prefixed lowercase ULID by default), stable across retries
    # - `job`: the job's key, e.g. "jobs.send_welcome", or "admin:jobs.import" for a slice
    # - `args`: JSON-safe arguments with String keys
    # - `scheduled_at`: when the job becomes due, or nil for "now"
    # - `attempts`: how many times the job has already run
    # - `concurrency`: a Concurrency::Lock, or nil
    # - `metadata`: JSON-safe data carried between enqueue and runs: retry counters per
    #   retry_on rule, resumable step progress, a captured locale, and anything middleware adds
    # - `unique`: a Unique::Lock, or nil
    # - `preserve_finished`: whether to keep the job once finished (nil: the backend's default)
    #
    # @api public
    # @since 0.1.0
    Envelope = Data.define(
      :id, :job, :args, :queue, :priority, :scheduled_at, :attempts, :enqueued_at, :concurrency, :metadata,
      :unique, :preserve_finished
    ) do
      # @api public
      # @since 0.1.0
      def initialize(metadata: {}, unique: nil, preserve_finished: nil, **attributes)
        super(metadata: metadata || {}, unique: unique, preserve_finished: preserve_finished, **attributes)
      end

      # @api public
      # @since 0.1.0
      def due?(now)
        scheduled_at.nil? || scheduled_at <= now
      end

      # @api public
      # @since 0.1.0
      def concurrency_limited?
        !concurrency.nil?
      end
    end
  end
end
