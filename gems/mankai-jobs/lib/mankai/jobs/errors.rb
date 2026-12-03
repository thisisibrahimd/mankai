# frozen_string_literal: true

module Mankai
  module Jobs
    # Base class for every error raised by mankai-jobs and its backends.
    #
    # @api public
    # @since 0.1.0
    class Error < StandardError
    end

    # Raised when a job key is not registered, is outside the jobs namespace, or does not resolve
    # to a Mankai::Jobs::Job.
    #
    # @api public
    # @since 0.1.0
    class UnknownJobError < Error
    end

    # Raised when job arguments cannot be represented as JSON without losing information.
    #
    # @api public
    # @since 0.1.0
    class SerializationError < Error
    end

    # Raised when a job's settings are invalid (e.g. a malformed concurrency rule).
    #
    # @api public
    # @since 0.1.0
    class ConfigurationError < Error
    end

    # Raised when a backend is asked for something it does not support.
    #
    # @api public
    # @since 0.1.0
    class UnsupportedError < Error
    end

    # Raised inside a job that runs longer than its `timeout` setting. Rescued like any other
    # error: match it with retry_on or discard_on.
    #
    # @api public
    # @since 0.1.0
    class JobTimeoutError < Error
    end

    # Raised by the inline backend when a job does not succeed.
    #
    # @api public
    # @since 0.1.0
    class JobFailedError < Error
      # @api public
      # @since 0.1.0
      attr_reader :outcome

      # @api public
      # @since 0.1.0
      def initialize(outcome)
        @outcome = outcome
        super("job #{outcome.envelope.job} (#{outcome.envelope.id}) #{outcome.status}: #{outcome.error&.message}")
      end
    end

    # Recorded for a job whose worker process exited while running it. Like the two errors below,
    # it is never raised inside a job: a different process records it after the fact.
    #
    # @api public
    # @since 0.1.0
    class ProcessExitError < Error
    end

    # Recorded for a job whose process stopped sending heartbeats.
    #
    # @api public
    # @since 0.1.0
    class ProcessPrunedError < Error
    end

    # Recorded for a job claimed by a process that no longer exists.
    #
    # @api public
    # @since 0.1.0
    class ProcessMissingError < Error
    end
  end
end
