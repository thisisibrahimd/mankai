# frozen_string_literal: true

module Mankai
  module Jobs
    # The contract every backend implements. Include it for a default #push_many and #close.
    #
    # Required:
    #   push(envelope)              -> Envelope   store one job
    #
    # Provided, override if you can do better:
    #   push_many(envelopes)        -> [Envelope] store several jobs (atomically if possible); the
    #                                  default calls push for each
    #
    # A backend that enforces unique jobs returns a Unique::Duplicate in
    # place of an Envelope that it did not store because an equal job exists. Release a job's
    # unique key when it ends, per Unique::Lock#released_by?.
    #
    # Optional: define these only if the backend supports them. `hanami jobs start` and
    # `hanami jobs clear` say so when a backend lacks the method they need.
    #   run(**options)              block and process jobs until stopped (worker processes)
    #   push_recurring(envelope, task_key:, run_at:) -> true, or false if already enqueued
    #   clear_finished(older_than:) delete finished jobs, return how many
    #   close                       release resources (called when the provider stops)
    #
    # To run jobs, call `runner.call(envelope, interrupted: -> { stopping? })` and persist the
    # Outcome: :succeeded, :discarded, :retry (at `retry_at`, keeping `metadata`, and using up an
    # attempt only if `counts_attempt?`), or :failed. Store `outcome.output` with a succeeded job
    # if you keep finished jobs, and honour `envelope.preserve_finished` when it is not nil.
    #
    # Give the provider either a backend object, or a factory: any object responding to
    # `call(context)` (a Mankai::Jobs::Context) that returns a backend. Adapter gems provide one,
    # e.g. `Mankai::Jobs::SQL.backend(**options)`.
    #
    # @api public
    # @since 0.1.0
    module Backend
      # @api public
      # @since 0.1.0
      def push_many(envelopes)
        envelopes.map { |envelope| push(envelope) }
      end

      # @api public
      # @since 0.1.0
      def close; end

      # The next envelope for a retry outcome.
      #
      # @api public
      # @since 0.1.0
      def self.retried(envelope, outcome)
        envelope.with(
          attempts: envelope.attempts + (outcome.counts_attempt? ? 1 : 0),
          scheduled_at: outcome.retry_at,
          metadata: outcome.metadata || envelope.metadata
        )
      end
    end
  end
end
