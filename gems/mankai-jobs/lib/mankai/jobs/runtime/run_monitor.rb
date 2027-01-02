# frozen_string_literal: true

module Mankai
  module Jobs
    module Runtime
      # Watches the runs of a backend that runs jobs on its own threads, and reports runs that hang.
      #
      # A run is hung when it is still going `hung_grace` seconds after its time limit, or, for a
      # job without `timeout`, `hung_after` seconds after it started (nil turns that off). Each hung
      # run is reported once: a `mankai.jobs.hung` event and a JobHungError for the error reporter,
      # whose backtrace is the stuck thread's.
      #
      # Reporting never interrupts the run: Thread#raise and Thread#kill can stop a thread anywhere,
      # such as inside a transaction or an `ensure`, so a run that hangs keeps running until it
      # returns or its process stops. `on_hung` is called with the envelopes of newly hung runs, for
      # backends that recover them by stopping the process.
      #
      # @api public
      # @since 0.2.0
      class RunMonitor
        # @api private
        # @since 0.2.0
        Run = Data.define(:thread, :envelope, :started_at, :time_limit)

        # Watches nothing: for backends that run jobs on the caller's thread.
        #
        # @api public
        # @since 0.2.0
        module Null
          # @api public
          # @since 0.2.0
          def self.watch(_envelope, _time_limit)
            yield
          end
        end

        # @api public
        # @since 0.2.0
        NULL = Null

        # Checks run at least this often (seconds).
        #
        # @api private
        # @since 0.2.0
        MAX_INTERVAL = 10

        # @param hung_after [Numeric, nil] seconds a run without a timeout may take; nil never reports it
        # @param hung_grace [Numeric] seconds a run may go past its time limit
        # @param on_hung [#call, nil] called with the envelopes of newly hung runs
        #
        # @api public
        # @since 0.2.0
        def initialize(
          instrumenter: Instrumenter::NULL, error_reporter: nil, logger: nil, hung_after: 3600, hung_grace: 60,
          on_hung: nil, clock: TimeLimit::MONOTONIC
        )
          self.class.validate!(hung_after: hung_after, hung_grace: hung_grace)
          @instrumenter = instrumenter
          @error_reporter = error_reporter
          @logger = logger
          @hung_after = hung_after
          @hung_grace = hung_grace
          @on_hung = on_hung
          @clock = clock
          @runs = {}
          @reported = Set.new
          @timer = nil
          @mutex = Mutex.new
        end

        # @raise [ConfigurationError] unless hung_after is nil or positive and hung_grace is positive
        #
        # @api private
        # @since 0.2.0
        def self.validate!(hung_after:, hung_grace:)
          unless hung_after.nil? || (Backoff.finite_non_negative?(hung_after) && hung_after.positive?)
            raise ConfigurationError, "hung_after must be a finite positive number of seconds, or nil"
          end
          return if Backoff.finite_non_negative?(hung_grace) && hung_grace.positive?

          raise ConfigurationError, "hung_grace must be a finite positive number of seconds"
        end

        # Runs the block as one watched run on the current thread.
        #
        # @param time_limit [TimeLimit, nil] the run's time limit
        #
        # @api public
        # @since 0.2.0
        def watch(envelope, time_limit)
          token = Object.new
          run = Run.new(thread: Thread.current, envelope: envelope, started_at: @clock.call,
            time_limit: time_limit&.seconds)
          @mutex.synchronize { @runs[token] = run }
          yield
        ensure
          @mutex.synchronize do
            @runs.delete(token)
            @reported.delete(token)
          end
        end

        # Reports runs that have become hung since the last check.
        #
        # @return [Array<Run>] the runs reported now
        #
        # @api public
        # @since 0.2.0
        def check
          now = @clock.call
          hung = newly_hung(now)
          hung.each { |run| report(run, now - run.started_at) }
          @on_hung&.call(hung.map(&:envelope)) if hung.any?
          hung
        end

        # Checks every #interval seconds on a timer thread, until #stop.
        #
        # @api public
        # @since 0.2.0
        def start
          timer = @mutex.synchronize do
            return self if @timer

            @timer = Timer.new(interval, on_error: method(:log_error)) { check }
          end
          timer.start
          self
        end

        # @api public
        # @since 0.2.0
        def stop
          timer = @mutex.synchronize do
            current = @timer
            @timer = nil
            current
          end
          timer&.stop
        end

        # Seconds between checks: often enough to notice a run soon after its grace runs out.
        #
        # @api public
        # @since 0.2.0
        def interval
          (@hung_grace / 2.0).clamp(1, MAX_INTERVAL)
        end

        # @api public
        # @since 0.2.0
        def running
          @mutex.synchronize { @runs.size }
        end

        private

        # @api private
        # @since 0.2.0
        def newly_hung(now)
          @mutex.synchronize do
            fresh = @runs.select { |token, run| !@reported.include?(token) && hung?(run, now) }
            @reported.merge(fresh.keys)
            fresh.values
          end
        end

        # @api private
        # @since 0.2.0
        def hung?(run, now)
          threshold = run.time_limit ? run.time_limit + @hung_grace : @hung_after
          !threshold.nil? && now - run.started_at >= threshold
        end

        # @api private
        # @since 0.2.0
        def report(run, running_for)
          backtrace = run.thread.backtrace || []
          instrument_hung(run, running_for, backtrace)
          report_error(run, hung_error(run, running_for, backtrace))
        end

        # @api private
        # @since 0.3.0
        def instrument_hung(run, running_for, backtrace)
          @instrumenter.instrument(:hung, envelope: run.envelope, running_for: running_for,
            time_limit: run.time_limit, backtrace: backtrace)
        rescue StandardError => exception
          log_error(exception)
        end

        # @api private
        # @since 0.2.0
        def hung_error(run, running_for, backtrace)
          limit = run.time_limit ? "its #{run.time_limit}s timeout" : "no timeout"
          error = JobHungError.new(
            "#{run.envelope.job} #{run.envelope.id} has been running for #{running_for.round}s (#{limit})"
          )
          error.set_backtrace(backtrace)
          error
        end

        # @api private
        # @since 0.2.0
        def report_error(run, error)
          @error_reporter&.call(error, job: run.envelope.job, id: run.envelope.id,
            attempts: run.envelope.attempts + 1, status: :hung)
        rescue StandardError => exception
          log_error(exception)
        end

        # @api private
        # @since 0.2.0
        def log_error(exception)
          Logging.error(
            @logger, "hung-run check failed",
            error: exception.class.name, message: exception.message
          )
        end
      end
    end
  end
end
