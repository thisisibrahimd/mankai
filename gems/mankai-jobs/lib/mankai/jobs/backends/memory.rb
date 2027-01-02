# frozen_string_literal: true

module Mankai
  module Jobs
    module Backends
      # Keeps jobs in memory until you run them with #drain. Meant for tests.
      #
      #   backend.enqueued                 # => [Envelope, ...]
      #   backend.enqueued("jobs.welcome") # filtered by job key
      #   backend.drain                    # runs due jobs, including retries that become due
      #   backend.failed                   # outcomes of jobs that failed for good
      #
      # Unique jobs are enforced; concurrency limits and recurring tasks are not.
      #
      # @api public
      # @since 0.1.0
      class Memory
        include Backend

        # @api public
        # @since 0.1.0
        def self.factory
          lambda do |context|
            serializer = context.runner.serializer if context.runner.respond_to?(:serializer)
            new(runner: context.runner, clock: context.clock, serializer: serializer)
          end
        end

        # @api public
        # @since 0.1.0
        def initialize(runner:, clock: -> { Time.now.utc }, serializer: nil)
          @runner = runner
          @clock = clock
          @serializer = serializer
          @jobs = []
          @outcomes = []
          @mutex = Mutex.new
          @unique = Unique::Locks.new(clock: clock)
        end

        # The serializer used to encode job arguments for this backend, for test matchers.
        #
        # @return [Serializer]
        #
        # @api public
        # @since 0.3.0
        def serializer
          @serializer || (@runner.serializer if @runner.respond_to?(:serializer)) || Serializer.default
        end

        # @api public
        # @since 0.1.0
        def outcomes
          @mutex.synchronize { @outcomes.dup }
        end

        # @api public
        # @since 0.1.0
        def push(envelope)
          duplicate = @unique.acquire(envelope)
          return duplicate if duplicate

          @mutex.synchronize { @jobs << envelope }
          envelope
        end

        # @api public
        # @since 0.1.0
        def enqueued(job_key = nil)
          jobs = @mutex.synchronize { @jobs.dup }
          job_key ? jobs.select { |envelope| envelope.job == job_key.to_s } : jobs
        end

        # @api public
        # @since 0.1.0
        def failed
          @mutex.synchronize { @outcomes.select(&:failed?) }
        end

        # @api public
        # @since 0.1.0
        def clear
          @mutex.synchronize do
            @jobs.clear
            @outcomes.clear
          end
          @unique.clear
        end

        # Runs every due job, oldest first, until none are due. Retries are re-queued with their
        # retry time; pass `now:` (or move your clock) to make them due.
        #
        # @param only [#include?, nil] restrict to envelopes whose ids are included (jobs those
        #   jobs enqueue are included too)
        # @return [Array<Outcome>] the outcomes of this drain
        #
        # @api public
        # @since 0.1.0
        def drain(now: nil, only: nil)
          results = []
          allowed = only && Set.new(only)
          loop do
            before = @mutex.synchronize { @jobs.map(&:id) }
            envelope = take_due(now || @clock.call, allowed)
            break unless envelope

            outcome = @runner.call(envelope)
            results << outcome
            @unique.finish(envelope, outcome)
            push(Backend.retried(envelope, outcome)) if outcome.retry?
            # Jobs enqueued by this job belong to the same drain.
            allowed&.merge(@mutex.synchronize { @jobs.map(&:id) } - before)
          end
          results
        ensure
          @mutex.synchronize { @outcomes.concat(results) }
        end

        private

        # @api private
        # @since 0.1.0
        def take_due(now, allowed)
          @mutex.synchronize do
            index = @jobs.index { |envelope| envelope.due?(now) && (allowed.nil? || allowed.include?(envelope.id)) }
            index && @jobs.delete_at(index)
          end
        end
      end
    end
  end
end
