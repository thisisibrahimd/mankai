# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Jobs
    # The public API for enqueuing jobs. In a Hanami app, inject it as Deps["queue.enqueuer"].
    #
    #   enqueuer.call("jobs.send_welcome", {user_id: 1})
    #   enqueuer.call("jobs.send_welcome", {user_id: 1}, wait: 60, queue: "low")
    #   enqueuer.call_many([["jobs.send_welcome", {user_id: 1}], ["jobs.send_welcome", {user_id: 2}]])
    #
    # Before a job is pushed, its `before_enqueue` callbacks run, then the enqueue middleware.
    # Each may cancel the enqueue by returning a Failure, or return a changed Envelope (to add
    # metadata, say). One that raises cancels the enqueue too. After a successful push, the job's
    # `after_enqueue` callbacks run; the job is stored by then, so one that raises is logged and
    # reported, and the enqueue still succeeds.
    #
    # Returns a Result rather than raising, so callers decide what an enqueue failure means.
    #
    # @api public
    # @since 0.1.0
    class Enqueuer
      include Dry::Monads[:result]

      # @api private
      # @since 0.1.0
      attr_reader :builder, :backend, :middleware, :instrumenter, :error_reporter, :logger

      # @param middleware [Array<#call>] objects called with an Envelope, returning an Envelope,
      #   a Success(Envelope), or a Failure to cancel
      # @param error_reporter [#call, nil] called with (error, context Hash) when an after_enqueue
      #   callback raises
      #
      # @api public
      # @since 0.1.0
      def initialize(builder:, backend:, middleware: [], instrumenter: Instrumenter::NULL, error_reporter: nil,
                     logger: nil)
        @builder = builder
        @backend = backend
        @middleware = middleware.to_a.freeze
        @instrumenter = instrumenter
        @error_reporter = error_reporter
        @logger = logger
      end

      # @return [Dry::Monads::Result] Success(Envelope), or Failure (see EnvelopeBuilder#call),
      #   Failure[:cancelled, value] when a callback or middleware cancelled it,
      #   Failure[:callback_error, exception] when a before_enqueue callback or middleware raised,
      #   Failure[:duplicate, existing_job_id] when a unique job like it already exists, or
      #   Failure[:backend_error, exception] when the backend raised
      #
      # @api public
      # @since 0.1.0
      def call(job_key, args = {}, **options)
        prepare_request(job_key, args, options).bind do |job, prepared|
          push { instrumenter.instrument(:enqueue, envelope: prepared) { backend.push(prepared) } }.bind do |pushed|
            next Failure[:duplicate, pushed.existing_id] if pushed.is_a?(Unique::Duplicate)

            Success(after_enqueue(job, pushed))
          end
        end
      end

      # Enqueues several jobs in one backend call. Nothing is enqueued if any request is invalid
      # or cancelled. Unique jobs that already exist are skipped: they appear in the result as
      # Unique::Duplicate (with `envelope` and `existing_id`) instead of an Envelope.
      #
      # @param requests [Array<Array>] each is [job_key, args] or [job_key, args, options]
      # @return [Dry::Monads::Result] Success(Array<Envelope, Unique::Duplicate>) or the first Failure
      #
      # @api public
      # @since 0.1.0
      def call_many(requests)
        prepare_batch(requests).bind do |prepared|
          envelopes = prepared.map(&:last)
          push { instrumenter.instrument(:enqueue_many, envelopes: envelopes) { backend.push_many(envelopes) } }
            .fmap do |pushed|
              prepared.zip(pushed).map do |(job, _), result|
                result.is_a?(Envelope) ? after_enqueue(job, result) : result
              end
            end
        end
      end

      private

      # @api private
      # @since 0.3.0
      def prepare_batch(requests)
        unless requests.respond_to?(:each) && !requests.is_a?(Hash) && !requests.is_a?(String)
          return Failure[:invalid_options,
            "requests must be an Array of [job_key, args, options], got #{requests.class}"]
        end

        prepared = []
        requests.each do |entry|
          result = prepare_entry(entry)
          return result if result.failure?

          prepared << result.value!
        end
        Success(prepared)
      end

      # @api private
      # @since 0.3.0
      def prepare_entry(entry)
        unless entry.is_a?(Array) && entry.length.between?(1, 3)
          return Failure[:invalid_options,
            "each request must be an Array of [job_key], [job_key, args], or [job_key, args, options], " \
            "got #{entry.inspect}"]
        end

        prepare_request(entry[0], entry.fetch(1, {}), entry.fetch(2, {}))
      end

      # @api private
      # @since 0.3.0
      ALLOWED_OPTIONS = %i[queue priority at wait].freeze
      private_constant :ALLOWED_OPTIONS

      # @api private
      # @since 0.3.0
      def prepare_request(job_key, args, options)
        validate_options(options).bind do
          builder.call(job_key, args, **options).bind do |envelope|
            job = builder.registry.fetch(envelope.job)
            prepare(job, envelope).bind do |prepared|
              builder.revalidate(prepared, original: envelope).fmap do |final|
                final_job = final.job == envelope.job ? job : builder.registry.fetch(final.job)
                [final_job, final]
              end
            end
          end
        end
      rescue UnknownJobError => exception
        Failure[:unknown_job, exception.message]
      end

      # @api private
      # @since 0.3.0
      def validate_options(options)
        return Failure[:invalid_options, "options must be a Hash, got #{options.class}"] unless options.is_a?(Hash)

        unknown = options.keys - ALLOWED_OPTIONS
        return Success() if unknown.empty?

        Failure[:invalid_options, "unknown enqueue options: #{unknown.map(&:inspect).join(", ")}"]
      end

      # @api private
      # @since 0.1.0
      def prepare(job, envelope)
        steps = job.class.callbacks(:before_enqueue).map { |callback| ->(env) { callback.call(job, env) } } + middleware

        steps.reduce(Success(envelope)) do |result, step|
          result.bind { |current| run_step(step, current) }
        end
      end

      # Runs one before_enqueue callback or middleware, and reads what it returned.
      #
      # @api private
      # @since 0.1.0
      def run_step(step, envelope)
        outcome = step.call(envelope)
      rescue StandardError => exception
        Failure[:callback_error, exception]
      else
        case outcome
        when Dry::Monads::Result::Failure then Failure[:cancelled, outcome.failure]
        when Dry::Monads::Result::Success then outcome.value!.is_a?(Envelope) ? outcome : Success(envelope)
        when Envelope then Success(outcome)
        else Success(envelope)
        end
      end

      # @api private
      # @since 0.1.0
      def after_enqueue(job, envelope)
        job.class.callbacks(:after_enqueue).each do |callback|
          callback.call(job, envelope)
        rescue StandardError => exception
          report_after_enqueue(envelope, exception)
        end
        envelope
      end

      # The job is already stored: raising now would make callers retry and enqueue it twice.
      #
      # @api private
      # @since 0.1.0
      def report_after_enqueue(envelope, error)
        Logging.error(
          logger, "after_enqueue failed",
          job: envelope.job, id: envelope.id, error: error.class.name, message: error.message
        )
        error_reporter&.call(error, job: envelope.job, id: envelope.id, attempts: 0, status: :enqueued)
      rescue StandardError => exception
        Logging.error(logger, "error reporter failed", error: exception.class.name, message: exception.message)
      end

      # @api private
      # @since 0.1.0
      def push
        Success(yield)
      rescue StandardError => exception
        Failure[:backend_error, exception]
      end
    end
  end
end
