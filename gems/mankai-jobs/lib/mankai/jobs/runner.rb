# frozen_string_literal: true

module Mankai
  module Jobs
    # Runs one Envelope and reports an Outcome. Backends call this; it never touches storage.
    # Each run is a Runner::Execution, so runs share nothing but the collaborators below.
    #
    # Steps: resolve the job, load and check its arguments, run it (through middleware and the
    # job's own callbacks), turn the result into an Outcome via the retry policy, then publish
    # events, report final failures, and run after_discard callbacks.
    #
    # @api public
    # @since 0.1.0
    class Runner
      # Never recorded as a job failure: these stop the process.
      #
      # @api private
      # @since 0.1.0
      FATAL = [SignalException, NoMemoryError].freeze

      # @api private
      # @since 0.1.0
      NEVER = -> { false }

      # @api private
      # @since 0.1.0
      KEYWORD_PARAM_TYPES = %i[key keyreq].freeze

      # Envelope metadata key counting snoozes.
      #
      # @api private
      # @since 0.1.0
      SNOOZES = "snoozes"

      # @api private
      # @since 0.1.0
      attr_reader :registry, :retry_policy, :middleware, :serializer, :instrumenter, :error_reporter, :logger, :clock

      # @param error_reporter [#call, nil] called with (error, context Hash) when a job fails for
      #   good, and when a retry_on/discard_on rule with `report: true` matches
      #
      # @api public
      # @since 0.1.0
      def initialize(
        registry:, retry_policy: nil, middleware: Middleware::Chain.new, serializer: Serializer.default,
        instrumenter: Instrumenter::NULL, error_reporter: nil, logger: nil, clock: -> { Time.now.utc }
      )
        @registry = registry
        @retry_policy = retry_policy || RetryPolicy.new(clock: clock)
        @middleware = middleware.is_a?(Middleware::Chain) ? middleware : Middleware::Chain.new(middleware)
        @serializer = serializer
        @instrumenter = instrumenter
        @error_reporter = error_reporter
        @logger = logger
        @clock = clock
      end

      # @param interrupted [#call] returns true when the worker is stopping; resumable jobs pause
      #   at their next checkpoint
      # @param monitor [Runtime::RunMonitor, Runtime::RunMonitor::Null] watches the run while it
      #   runs, so a backend can report it if it hangs
      # @return [Outcome]
      #
      # @api public
      # @since 0.1.0
      def call(envelope, interrupted: NEVER, monitor: Runtime::RunMonitor::NULL)
        Execution.new(runner: self, envelope: envelope, interrupted: interrupted, monitor: monitor).call
      end

      # The outcome for a job whose run was lost with its process (a WorkerLostError, recorded by
      # another process). The job doesn't run: `error` goes through its retry rules as if the job
      # had raised it, and the usual events, error reporter and after_discard callbacks follow.
      #
      # @param error [Exception] what to record, usually a WorkerLostError
      # @return [Outcome]
      # @api public
      # @since 0.2.0
      def recover(envelope, error)
        Execution.new(runner: self, envelope: envelope, interrupted: NEVER).recover(error)
      end

      # Whether the job for an envelope asked to finish inside its own transaction (backends that
      # support it check this before running the job).
      #
      # @api public
      # @since 0.1.0
      def transactional?(envelope)
        Runner.transactional_job?(registry.fetch(envelope.job))
      rescue UnknownJobError
        false
      end

      # Whether a job's #call declares a keyword (looking past wrappers such as dry-operation's).
      #
      # @api public
      # @since 0.1.0
      def self.accepts?(job, keyword)
        method = job.method(:call)
        while method
          params = method.parameters
          return true if params.any? { |type, name| KEYWORD_PARAM_TYPES.include?(type) && name == keyword }
          break unless params.any? { |type, _| type == :keyrest }

          method = method.super_method
        end
        false
      end

      # @api private
      # @since 0.1.0
      def self.transactional_job?(job)
        setting(job, :transactional) == true
      end

      # @api private
      # @since 0.1.0
      def self.setting(job, name)
        job.class.config.public_send(name)
      end
    end
  end
end
