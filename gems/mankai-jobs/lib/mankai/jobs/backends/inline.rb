# frozen_string_literal: true

module Mankai
  module Jobs
    module Backends
      # Runs each job immediately, in the caller's thread, when it is pushed. Scheduling (`at:`,
      # `wait:`) and retries are ignored: a job runs once.
      #
      # By default a job that does not succeed raises JobFailedError from the push, so scripts and
      # tests notice. Use `Inline.factory(raise_on_failure: false)` to only log it.
      #
      # @api public
      # @since 0.1.0
      class Inline
        include Backend

        # @api public
        # @since 0.1.0
        def self.factory(raise_on_failure: true)
          lambda do |context|
            new(runner: context.runner, clock: context.clock, logger: context.logger,
              raise_on_failure: raise_on_failure)
          end
        end

        # @api public
        # @since 0.1.0
        def initialize(runner:, clock: -> { Time.now.utc }, logger: nil, raise_on_failure: true)
          @runner = runner
          @logger = logger
          @raise_on_failure = raise_on_failure
          @unique = Unique::Locks.new(clock: clock)
        end

        # @api public
        # @since 0.1.0
        def push(envelope)
          duplicate = @unique.acquire(envelope)
          return duplicate if duplicate

          outcome = nil
          begin
            outcome = @runner.call(envelope)
          ensure
            # Inline jobs never run again, so a retry ends them like a failure.
            outcome ? @unique.finish(envelope, outcome, retries: false) : @unique.release(envelope, :failed)
          end
          return envelope if outcome.succeeded? || outcome.discarded?

          raise JobFailedError, outcome if @raise_on_failure

          Logging.error(
            @logger, "inline job failed",
            job: envelope.job, id: envelope.id, status: outcome.status, message: outcome.error&.message
          )
          envelope
        end
      end
    end
  end
end
