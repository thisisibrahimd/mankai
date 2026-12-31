# frozen_string_literal: true

module Mankai
  module Jobs
    # What happened when a job ran, and what the backend should do next.
    #
    # status is one of:
    # - :succeeded  mark the job finished
    # - :discarded  mark the job finished, without recording a failure
    # - :retry      run it again no earlier than retry_at
    # - :failed     record it as failed; it stays until retried or discarded by hand
    #
    # `retry_reason` says why a :retry runs again (nil for other statuses):
    # - :failed       the run failed; it uses up an attempt
    # - :interrupted  the run was stopped (e.g. a resumable job paused for a shutdown)
    # - :snoozed      the job asked to run again later
    # Only :failed uses up an attempt (see #counts_attempt?).
    #
    # `metadata` is the envelope metadata to store for the next run (nil: unchanged).
    # `rule` is the retry_on/discard_on rule that decided the outcome, if any.
    # `output` is the JSON-safe value to record for a succeeded job (see the record_output setting).
    #
    # @api public
    # @since 0.1.0
    Outcome = Data.define(:status, :envelope, :error, :retry_at, :retry_reason, :value, :metadata, :rule,
      :output) do
      # @api public
      # @since 0.1.0
      def self.succeeded(envelope, value = nil, output: nil)
        new(status: :succeeded, envelope: envelope, value: value, output: output)
      end

      # @api public
      # @since 0.1.0
      def self.discarded(envelope, error = nil, metadata: nil)
        new(status: :discarded, envelope: envelope, error: error, metadata: metadata)
      end

      # @api public
      # @since 0.1.0
      def self.retry(envelope, error, at:, metadata: nil, reason: :failed)
        new(status: :retry, envelope: envelope, error: error, retry_at: at, retry_reason: reason, metadata: metadata)
      end

      # @api public
      # @since 0.1.0
      def self.failed(envelope, error, metadata: nil)
        new(status: :failed, envelope: envelope, error: error, metadata: metadata)
      end

      # @api public
      # @since 0.1.0
      def initialize(
        status:, envelope:, error: nil, retry_at: nil, retry_reason: nil, value: nil, metadata: nil, rule: nil,
        output: nil
      )
        if retry_reason && !self.class::RETRY_REASONS.include?(retry_reason)
          raise ArgumentError,
            "retry_reason must be one of #{self.class::RETRY_REASONS.inspect}, got #{retry_reason.inspect}"
        end

        super
      end

      # @api public
      # @since 0.1.0
      def succeeded?
        status == :succeeded
      end

      # @api public
      # @since 0.1.0
      def discarded?
        status == :discarded
      end

      # @api public
      # @since 0.1.0
      def retry?
        status == :retry
      end

      # @api public
      # @since 0.1.0
      def failed?
        status == :failed
      end

      # Whether the next run uses up an attempt: false for interrupted and snoozed runs.
      #
      # @api public
      # @since 0.1.0
      def counts_attempt?
        retry_reason.nil? || retry_reason == :failed
      end

      # The job asked to run again later: a :retry that is not a failure.
      #
      # @api public
      # @since 0.1.0
      def snoozed?
        retry_reason == :snoozed
      end

      # Given up on: discarded, or failed for good.
      #
      # @api public
      # @since 0.1.0
      def final_failure?
        discarded? || failed?
      end

      # @api public
      # @since 0.1.0
      def with_metadata(metadata)
        with(metadata: metadata)
      end
    end

    # Why a :retry outcome runs again.
    #
    # @api public
    # @since 0.1.0
    Outcome::RETRY_REASONS = %i[failed interrupted snoozed].freeze
  end
end
