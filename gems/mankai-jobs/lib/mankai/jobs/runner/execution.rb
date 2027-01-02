# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Jobs
    class Runner
      # One run of one envelope. Holds the run's state (the job, its arguments, its resumable
      # steps, the raw error), so a job instance shared across threads never carries it.
      #
      # @api private
      # @since 0.1.0
      class Execution
        # @api private
        # @since 0.1.0
        attr_reader :envelope, :job, :args, :steps, :time_limit

        # @param runner [Runner] supplies the registry, middleware, retry policy and the rest
        # @param interrupted [#call] returns true when the worker is stopping
        # @param monitor [Runtime::RunMonitor, Runtime::RunMonitor::Null] watches the run
        #
        # @api private
        # @since 0.1.0
        def initialize(runner:, envelope:, interrupted:, monitor: Runtime::RunMonitor::NULL)
          @runner = runner
          @envelope = envelope
          @interrupted = interrupted
          @monitor = monitor
        end

        # @return [Outcome]
        #
        # @api private
        # @since 0.1.0
        def call
          outcome = with_progress(attempt)
          finish(outcome)
          outcome
        end

        # Decides the outcome of a run lost with its process, without running the job: `error` is
        # handled as if the job had raised it, so retry rules, events, the error reporter and
        # after_discard callbacks apply.
        #
        # @return [Outcome]
        #
        # @api private
        # @since 0.2.0
        def recover(error)
          outcome =
            begin
              @job = @runner.registry.fetch(envelope.job)
              outcome_for(error)
            rescue UnknownJobError, ConfigurationError
              final_failure(error)
            end
          finish(outcome)
          outcome
        end

        private

        # @api private
        # @since 0.1.0
        def attempt
          prepare || run
        rescue UnknownJobError, ConfigurationError, SerializationError => exception
          # Nothing to retry: the code for this job is gone, was never allowed, is set up wrong,
          # or its stored arguments cannot be loaded.
          final_failure(exception)
        rescue Exception => exception # rubocop:disable Lint/RescueException
          # Anything else a job raises is the job's failure, including SystemStackError, ScriptErrors
          # (NotImplementedError) and SystemExit. Letting them escape would kill the worker thread
          # and leave the job claimed with nobody to finish it.
          raise if FATAL.any? { |fatal| exception.is_a?(fatal) }

          outcome_for(exception)
        end

        # The outcome of a run that raised `exception`: per the retry policy once the job is known.
        #
        # @api private
        # @since 0.1.0
        def outcome_for(exception)
          @raw_error = exception
          job ? decide(exception: exception) : Outcome.failed(envelope, ErrorInfo.from_exception(exception))
        end

        # @api private
        # @since 0.1.0
        def final_failure(exception)
          @raw_error = exception
          Outcome.failed(envelope, ErrorInfo.from_exception(exception))
        end

        # Resolves the job, its arguments, its time limit and its steps.
        #
        # @return [Outcome, nil] a failed outcome when the arguments are invalid
        #
        # @api private
        # @since 0.1.0
        def prepare
          @job = @runner.registry.fetch(envelope.job)
          invalid = load_arguments
          return invalid if invalid

          @time_limit = TimeLimit.new(Runner.setting(job, :timeout), label: job.class)
          return unless Runner.accepts?(job, :steps)

          if Runner.transactional_job?(job)
            # Rolling back a run would undo work whose progress the steps already recorded.
            raise ConfigurationError, "#{envelope.job} is transactional, so it cannot use resumable steps"
          end

          @steps = Steps.new(envelope.metadata[Steps::METADATA_KEY], interrupted: @interrupted, time_limit: time_limit)
          nil
        end

        # @return [Outcome, nil] a failed outcome when the arguments no longer satisfy the contract
        #
        # @api private
        # @since 0.1.0
        def load_arguments
          loaded = @runner.serializer.load(envelope.args)
          contract = job.class.contract
          result = contract&.call(loaded)
          if result.nil? || result.success?
            @args = result ? result.to_h : loaded.transform_keys(&:to_sym)
            return
          end

          # Arguments that no longer satisfy the contract will not fix themselves on retry.
          Outcome.failed(
            envelope,
            ErrorInfo.new(class_name: "Mankai::Jobs::InvalidArguments", message: result.errors.to_h.inspect,
              backtrace: [])
          )
        end

        # @api private
        # @since 0.1.0
        def run
          result = @monitor.watch(envelope, time_limit) do
            catch(Steps::INTERRUPT) do
              @runner.instrumenter.instrument(:perform, envelope: envelope, job: job) do
                @runner.middleware.call(envelope, job) { perform }
              end
            end
          end

          # Paused at a checkpoint by a stopping worker: run again soon, without using an attempt.
          return Outcome.retry(envelope, nil, at: now, reason: :interrupted) if result.equal?(Steps::INTERRUPT)

          interpret(result)
        end

        # Runs the job's #call inside its before, around and after callbacks.
        #
        # @api private
        # @since 0.1.0
        def perform
          stopped = run_callbacks(:before)
          return stopped if stopped

          body = -> { job.call(**keyword_arguments) }
          result = wrap_around_callbacks(body).call
          run_callbacks(:after, result) unless failure?(result)
          result
        end

        # @return [Dry::Monads::Result::Failure, nil] the Failure a before callback stopped the
        #   run with
        #
        # @api private
        # @since 0.1.0
        def run_callbacks(kind, *result)
          callbacks(kind).each do |callback|
            returned = callback.call(job, envelope, *result)
            return returned if kind == :before && failure?(returned)
          end
          nil
        end

        # @api private
        # @since 0.1.0
        def callbacks(kind)
          job.class.all_callbacks.select { |callback| callback.kind == kind }
        end

        # @api private
        # @since 0.1.0
        def keyword_arguments
          kwargs = args
          kwargs = kwargs.merge(envelope: envelope) if Runner.accepts?(job, :envelope)
          kwargs = kwargs.merge(steps: steps) if steps
          kwargs = kwargs.merge(time_limit: time_limit) if Runner.accepts?(job, :time_limit)
          kwargs
        end

        # Nests the body inside the around callbacks, the first declared outermost.
        #
        # @api private
        # @since 0.1.0
        def wrap_around_callbacks(body)
          callbacks(:around).reverse.reduce(body) do |inner, callback|
            if callback.target.is_a?(Symbol)
              -> { callback.call(job, envelope, &inner) }
            else
              -> { callback.call(job, envelope, inner) }
            end
          end
        end

        # @api private
        # @since 0.1.0
        def interpret(result)
          return Outcome.succeeded(envelope, result, output: output(result)) unless failure?(result)

          decide(failure: result.failure)
        end

        # The value to record for a successful run, when the job asks for it. A value that is not
        # JSON-safe is logged and left out: the job did its work, so it still succeeded.
        #
        # @api private
        # @since 0.1.0
        def output(result)
          return unless Runner.setting(job, :record_output)

          value = result.is_a?(Dry::Monads::Result::Success) ? result.value! : result
          @runner.serializer.dump_value(value, "output")
        rescue SerializationError => exception
          log_warn("not recording output", job: envelope.job, id: envelope.id, message: exception.message)
          nil
        end

        # @api private
        # @since 0.1.0
        def decide(exception: nil, failure: nil)
          return snooze(failure) if failure.is_a?(Performable::Snooze)

          error = exception ? ErrorInfo.from_exception(exception) : ErrorInfo.from_failure(failure)
          request = failure if failure.is_a?(Performable::Discard) || failure.is_a?(Performable::Retry)
          @runner.retry_policy.call(job: job, envelope: envelope, error: error, request: request,
            exception: exception, failure: failure)
        rescue StandardError => policy_error
          log_error(
            "retry policy failed",
            job: envelope.job, id: envelope.id, error: policy_error.class.name, message: policy_error.message
          )
          fallback_error = error || (exception ? ErrorInfo.from_exception(exception) : ErrorInfo.from_failure(failure))
          Outcome.failed(envelope, fallback_error)
        end

        # "Not yet" rather than "failed": run again later without using up an attempt.
        #
        # @api private
        # @since 0.1.0
        def snooze(request)
          snoozes = envelope.metadata.fetch(SNOOZES, 0) + 1
          Outcome.retry(
            envelope, nil, at: now + request.wait, reason: :snoozed,
            metadata: envelope.metadata.merge(SNOOZES => snoozes)
          )
        end

        # Keeps resumable progress across retries and interruptions.
        #
        # @api private
        # @since 0.1.0
        def with_progress(outcome)
          return outcome unless steps&.started? && !outcome.succeeded?

          outcome.with_metadata((outcome.metadata || envelope.metadata).merge(Steps::METADATA_KEY => steps.progress))
        end

        # Publishes the outcome's event, reports final failures and runs after_discard callbacks.
        #
        # @api private
        # @since 0.1.0
        def finish(outcome)
          return if outcome.succeeded?

          publish_outcome(outcome)
          return if outcome.snoozed?

          error = @raw_error || outcome.error
          report(error, outcome) if outcome.failed? || outcome.rule&.report
          after_discard(error) if outcome.final_failure?
        end

        # @api private
        # @since 0.3.0
        def publish_outcome(outcome)
          @runner.instrumenter.instrument(event_for(outcome), envelope: envelope, outcome: outcome)
        rescue StandardError => exception
          log_error(
            "instrumentation failed",
            job: envelope.job, id: envelope.id, error: exception.class.name, message: exception.message
          )
        end

        # @api private
        # @since 0.1.0
        def event_for(outcome)
          return :snooze if outcome.snoozed?

          {retry: :retry, discarded: :discard, failed: :fail}.fetch(outcome.status)
        end

        # @api private
        # @since 0.1.0
        def report(error, outcome)
          reporter = @runner.error_reporter
          return unless reporter && error

          # Always an exception: a returned Failure or invalid arguments come as a JobFailedError.
          error = JobFailedError.new(outcome) unless error.is_a?(Exception)
          reporter.call(error, job: envelope.job, id: envelope.id, attempts: envelope.attempts + 1,
            status: outcome.status)
        rescue StandardError => exception
          log_error("error reporter failed", error: exception.class.name, message: exception.message)
        end

        # @api private
        # @since 0.1.0
        def after_discard(error)
          # No job when its key could not be resolved.
          return unless job

          job.class.callbacks(:after_discard).each do |callback|
            callback.call(job, envelope, error)
          rescue StandardError => exception
            log_error(
              "after_discard failed",
              job: envelope.job, id: envelope.id, error: exception.class.name, message: exception.message
            )
            report(exception, Outcome.failed(envelope, ErrorInfo.from_exception(exception)))
          end
        end

        # @api private
        # @since 0.3.0
        def log_error(message, **details)
          Logging.error(logger, message, **details)
        rescue StandardError
          nil
        end

        # @api private
        # @since 0.3.0
        def log_warn(message, **details)
          Logging.warn(logger, message, **details)
        rescue StandardError
          nil
        end

        # @api private
        # @since 0.1.0
        def failure?(result)
          result.is_a?(Dry::Monads::Result::Failure)
        end

        # @api private
        # @since 0.1.0
        def now
          @runner.clock.call
        end

        # @api private
        # @since 0.1.0
        def logger
          @runner.logger
        end
      end
    end
  end
end
