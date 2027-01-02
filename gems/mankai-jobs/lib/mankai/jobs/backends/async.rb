# frozen_string_literal: true

module Mankai
  module Jobs
    module Backends
      # Runs jobs on a pool of threads inside the current process, with scheduling and retries
      # held in memory. Good for development and small scripts: there is nothing to set up, but
      # jobs still waiting when the process exits are lost.
      #
      #   config.backend = Mankai::Jobs::Backends::Async.factory(threads: 3)   # or :async
      #
      # On #close, running jobs get `shutdown_timeout` seconds to finish; resumable jobs pause at
      # their next checkpoint. Runs still going `hung_grace` seconds past their time limit, or
      # `hung_after` seconds when their job has no timeout, are reported as hung (see
      # Runtime::RunMonitor) and keep running.
      #
      # @api public
      # @since 0.1.0
      class Async
        include Backend

        # @api public
        # @since 0.1.0
        def self.factory(threads: 3, shutdown_timeout: 5, hung_after: 3600, hung_grace: 60)
          lambda do |context|
            new(runner: context.runner, clock: context.clock, logger: context.logger, threads: threads,
              shutdown_timeout: shutdown_timeout, hung_after: hung_after, hung_grace: hung_grace)
          end
        end

        # @api public
        # @since 0.1.0
        def initialize(
          runner:, clock: -> { Time.now.utc }, logger: nil, threads: 3, shutdown_timeout: 5, hung_after: 3600,
          hung_grace: 60
        )
          validate_threads!(threads)
          validate_shutdown_timeout!(shutdown_timeout)
          @runner = runner
          @clock = clock
          @logger = logger
          @threads = threads
          @shutdown_timeout = shutdown_timeout
          @hung_after = hung_after
          @hung_grace = hung_grace
          @monitor = build_monitor
          @ready = Thread::Queue.new
          @scheduled = []
          @mutex = Mutex.new
          @wakeup = ConditionVariable.new
          @running = 0
          @pending = 0 # pushed and not yet finished, so idleness has no gaps
          @stopping = false
          @started = false
          @pid = nil
          @workers = []
          @scheduler = nil
          @unique = Unique::Locks.new(clock: clock)
        end

        # @api public
        # @since 0.1.0
        def push(envelope)
          unique = @mutex.synchronize do
            reset_after_fork if forked?
            raise Error, "the async backend is closed" if @stopping

            @unique
          end

          duplicate = unique.acquire(envelope)
          return duplicate if duplicate

          begin
            closed = enqueue(envelope)
          rescue StandardError
            unique.release(envelope, :failed)
            raise
          end
          if closed
            unique.release(envelope, :failed)
            raise Error, "the async backend is closed"
          end

          envelope
        end

        # Jobs waiting to run (due or scheduled), plus how many are running now.
        #
        # @api public
        # @since 0.1.0
        def stats
          @mutex.synchronize do
            reset_after_fork if forked?
            {ready: @ready.size, scheduled: @scheduled.size, running: @running, pending: @pending}
          end
        end

        # Waits until no job is waiting or running (handy in scripts and tests).
        # @return [Boolean] false if the timeout passed first
        #
        # @api public
        # @since 0.1.0
        def wait_until_idle(timeout: 10)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          until stats[:pending].zero?
            return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

            sleep 0.01
          end
          true
        end

        # @api public
        # @since 0.1.0
        def close
          workers, scheduler, monitor, started, dropped, unique = stop_state
          dropped.each { |envelope| unique.release(envelope, :failed) }
          return unless started

          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @shutdown_timeout
          workers.each { |thread| thread.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
          scheduler&.join(1)
          monitor&.stop
          workers.each(&:kill)
        end

        private

        # @api private
        # @since 0.3.0
        def validate_threads!(value)
          return if value.is_a?(Integer) && value >= 1

          raise ConfigurationError, "threads must be a positive Integer, got #{value.inspect}"
        end

        # @api private
        # @since 0.3.0
        def validate_shutdown_timeout!(value)
          return if value.is_a?(Numeric) && !value.is_a?(Complex) && value.to_f.finite? && value >= 0

          raise ConfigurationError, "shutdown_timeout must be a non-negative finite number, got #{value.inspect}"
        end

        # @api private
        # @since 0.2.0
        def build_monitor
          Runtime::RunMonitor.new(
            instrumenter: @runner.instrumenter,
            error_reporter: @runner.error_reporter,
            logger: @logger,
            hung_after: @hung_after,
            hung_grace: @hung_grace
          )
        end

        # @api private
        # @since 0.2.0
        def enqueue(envelope)
          rollback = nil
          closed = @mutex.synchronize do
            reset_after_fork if forked?
            next true if @stopping

            rollback = start_if_needed
            next false if rollback

            @pending += 1
            if envelope.due?(@clock.call)
              @ready << envelope
            else
              @scheduled << envelope
              @scheduled.sort_by!(&:scheduled_at)
              @wakeup.signal
            end
            false
          end
          if rollback
            cleanup_failed_start(*rollback[:resources])
            raise rollback[:error]
          end
          closed
        end

        # @api private
        # @since 0.2.0
        def stop_state
          @mutex.synchronize do
            reset_after_fork if forked?
            @stopping = true
            @wakeup.broadcast
            @ready.close
            dropped = @scheduled.dup
            @scheduled.clear
            drain_ready(@ready, dropped)
            @pending -= dropped.size
            started = @started && @pid == Process.pid
            [@workers.dup, @scheduler, @monitor, started, dropped, @unique]
          end
        end

        # @api private
        # @since 0.3.0
        def drain_ready(ready, dropped)
          loop do
            envelope = ready.pop(true)
            break if envelope.nil?

            dropped << envelope
          end
        rescue ThreadError
          nil
        end

        # @api private
        # @since 0.2.0
        def stopping?
          @mutex.synchronize { @stopping }
        end

        # @api private
        # @since 0.2.0
        def forked?
          @started && @pid != Process.pid
        end

        # @api private
        # @since 0.2.0
        def reset_after_fork
          @ready = Thread::Queue.new
          @scheduled = []
          @wakeup = ConditionVariable.new
          @running = 0
          @pending = 0
          @stopping = false
          @started = false
          @pid = nil
          @workers = []
          @scheduler = nil
          @monitor = build_monitor
          @unique = Unique::Locks.new(clock: @clock)
        end

        # @api private
        # @since 0.3.0
        def start_if_needed
          return nil if @started

          ready = @ready
          unique = @unique
          monitor = @monitor
          workers = []
          scheduler = nil
          @threads.times { |index| workers << spawn_worker(index, ready, unique, monitor) }
          scheduler = spawn_scheduler(ready)
          monitor.start
          @workers = workers
          @scheduler = scheduler
          @pid = Process.pid
          @started = true
          nil
        rescue StandardError => exception
          reset_failed_start(ready)
          {error: exception, resources: [workers, scheduler, monitor]}
        end

        # @api private
        # @since 0.3.0
        def reset_failed_start(ready)
          ready.close
          @ready = Thread::Queue.new
          @wakeup.broadcast
          @workers = []
          @scheduler = nil
          @monitor = build_monitor
          @pid = nil
          @started = false
        end

        # @api private
        # @since 0.3.0
        def cleanup_failed_start(workers, scheduler, monitor)
          workers.each { |thread| thread.join(0.2) || thread.kill }
          scheduler&.then { |thread| thread.join(0.2) || thread.kill }
          monitor.stop
        rescue StandardError
          nil
        end

        # @api private
        # @since 0.1.0
        def spawn_worker(index, ready, unique, monitor)
          Thread.new do
            Thread.current.name = "mankai-jobs-async-#{index}"
            while (envelope = ready.pop)
              run_or_drop(envelope, unique, monitor)
            end
          end
        end

        # @api private
        # @since 0.3.0
        def run_or_drop(envelope, unique, monitor)
          should_run = @mutex.synchronize do
            if @stopping
              @pending -= 1
              false
            else
              @running += 1
              true
            end
          end
          unless should_run
            unique.release(envelope, :failed)
            return
          end

          begin
            perform(envelope, unique, monitor)
          ensure
            @mutex.synchronize do
              @running -= 1
              @pending -= 1
            end
          end
        end

        # @api private
        # @since 0.1.0
        def perform(envelope, unique, monitor)
          settled = false
          outcome = @runner.call(envelope, interrupted: -> { stopping? }, monitor: monitor)
          # A retry after close never runs.
          closing = stopping?
          unique.finish(envelope, outcome, retries: !closing)
          settled = true
          return unless outcome.retry?
          return log_dropped_retry(envelope) if closing

          retry_envelope(envelope, outcome, unique)
        rescue StandardError => exception
          unique.release(envelope, :failed)
          settled = true
          Logging.error(
            @logger, "async job crashed",
            job: envelope.job, id: envelope.id, error: exception.class.name, message: exception.message
          )
        ensure
          unique.release(envelope, :failed) unless settled
        end

        # @api private
        # @since 0.2.0
        def retry_envelope(envelope, outcome, unique)
          push(Backend.retried(envelope, outcome))
        rescue Error
          raise unless stopping?

          unique.release(envelope, :failed)
          log_dropped_retry(envelope)
        end

        # @api private
        # @since 0.2.0
        def log_dropped_retry(envelope)
          Logging.warn(@logger, "dropping retry", job: envelope.job, id: envelope.id, reason: "backend closed")
        end

        # @api private
        # @since 0.1.0
        def spawn_scheduler(ready)
          Thread.new do
            Thread.current.name = "mankai-jobs-async-scheduler"
            @mutex.synchronize do
              until @stopping || ready.closed? || !@ready.equal?(ready)
                now = @clock.call
                ready << @scheduled.shift while @scheduled.first&.due?(now)
                wait = @scheduled.first ? (@scheduled.first.scheduled_at - now).clamp(0.01, 1) : 1
                @wakeup.wait(@mutex, wait)
              end
            end
          end
        end
      end
    end
  end
end
