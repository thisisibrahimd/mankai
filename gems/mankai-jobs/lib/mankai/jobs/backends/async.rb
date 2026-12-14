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
          @monitor = Runtime::RunMonitor.new(instrumenter: runner.instrumenter, error_reporter: runner.error_reporter,
            logger: logger, hung_after: hung_after, hung_grace: hung_grace)
          @clock = clock
          @logger = logger
          @shutdown_timeout = shutdown_timeout
          @ready = Thread::Queue.new
          @scheduled = []
          @mutex = Mutex.new
          @wakeup = ConditionVariable.new
          @running = 0
          @pending = 0 # pushed and not yet finished, so idleness has no gaps
          @stopping = false
          @unique = Unique::Locks.new(clock: clock)
          @workers = Array.new(threads) { |index| spawn_worker(index) }
          @scheduler = spawn_scheduler
          @monitor.start
        end

        # @api public
        # @since 0.1.0
        def push(envelope)
          raise Error, "the async backend is closed" if @stopping

          duplicate = @unique.acquire(envelope)
          return duplicate if duplicate

          @mutex.synchronize { @pending += 1 }
          if envelope.due?(@clock.call)
            @ready << envelope
          else
            @mutex.synchronize do
              @scheduled << envelope
              @scheduled.sort_by!(&:scheduled_at)
              @wakeup.signal
            end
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
          @stopping = true
          @mutex.synchronize { @wakeup.signal }
          @ready.close
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @shutdown_timeout
          @workers.each { |thread| thread.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
          @scheduler.join(1)
          @monitor.stop
          @workers.each(&:kill)
        end

        private

        # @api private
        # @since 0.1.0
        def spawn_worker(index)
          Thread.new do
            Thread.current.name = "mankai-jobs-async-#{index}"
            while (envelope = @ready.pop)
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
          outcome = @runner.call(envelope, interrupted: -> { @stopping }, monitor: @monitor)
          # A retry after close never runs.
          @unique.finish(envelope, outcome, retries: !@stopping)
          return unless outcome.retry?

          if @stopping
            return @logger&.warn("[mankai-jobs] dropping retry of #{envelope.job} #{envelope.id}: backend closed")
          end

          push(Backend.retried(envelope, outcome))
        rescue StandardError => exception
          @unique.release(envelope, :failed)
          @logger&.error("[mankai-jobs] async job #{envelope.job} crashed: #{exception.class}: #{exception.message}")
        end

        # @api private
        # @since 0.1.0
        def spawn_scheduler
          Thread.new do
            Thread.current.name = "mankai-jobs-async-scheduler"
            @mutex.synchronize do
              until @stopping
                now = @clock.call
                @ready << @scheduled.shift while @scheduled.first&.due?(now)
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
