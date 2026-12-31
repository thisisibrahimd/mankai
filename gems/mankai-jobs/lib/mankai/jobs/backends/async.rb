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
          @mutex.synchronize do
            reset_after_fork if forked?
            raise Error, "the async backend is closed" if @stopping
          end

          duplicate = @unique.acquire(envelope)
          return duplicate if duplicate

          closed = enqueue(envelope)
          if closed
            @unique.release(envelope, :failed)
            raise Error, "the async backend is closed"
          end

          envelope
        end

        # Jobs waiting to run (due or scheduled), plus how many are running now.
        #
        # @api public
        # @since 0.1.0
        def stats
          @mutex.synchronize { {ready: @ready.size, scheduled: @scheduled.size, running: @running, pending: @pending} }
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
          workers, scheduler, monitor, started = stop_state
          return unless started

          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @shutdown_timeout
          workers.each { |thread| thread.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
          scheduler&.join(1)
          monitor&.stop
          workers.each(&:kill)
        end

        private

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
          @mutex.synchronize do
            reset_after_fork if forked?
            return true if @stopping

            ensure_started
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
        end

        # @api private
        # @since 0.2.0
        def stop_state
          @mutex.synchronize do
            @stopping = true
            @wakeup.signal
            @ready.close
            started = @started && @pid == Process.pid
            [@workers.dup, @scheduler, @monitor, started]
          end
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
        end

        # @api private
        # @since 0.2.0
        def ensure_started
          return if @started

          @pid = Process.pid
          @started = true
          ready = @ready
          @workers = Array.new(@threads) { |index| spawn_worker(index, ready) }
          @scheduler = spawn_scheduler(ready)
          @monitor.start
        end

        # @api private
        # @since 0.1.0
        def spawn_worker(index, ready)
          Thread.new do
            Thread.current.name = "mankai-jobs-async-#{index}"
            while (envelope = ready.pop)
              @mutex.synchronize { @running += 1 }
              begin
                perform(envelope)
              ensure
                @mutex.synchronize do
                  @running -= 1
                  @pending -= 1
                end
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def perform(envelope)
          outcome = @runner.call(envelope, interrupted: -> { stopping? }, monitor: @monitor)
          # A retry after close never runs.
          closing = stopping?
          @unique.finish(envelope, outcome, retries: !closing)
          return unless outcome.retry?
          return log_dropped_retry(envelope) if closing

          retry_envelope(envelope, outcome)
        rescue StandardError => exception
          @unique.release(envelope, :failed)
          Logging.error(
            @logger, "async job crashed",
            job: envelope.job, id: envelope.id, error: exception.class.name, message: exception.message
          )
        end

        # @api private
        # @since 0.2.0
        def retry_envelope(envelope, outcome)
          push(Backend.retried(envelope, outcome))
        rescue Error
          raise unless stopping?

          @unique.release(envelope, :failed)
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
              until @stopping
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
