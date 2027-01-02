# frozen_string_literal: true

require "securerandom"
require "socket"

module Mankai
  module Jobs
    module SQL
      # The long-running processes of the SQL backend.
      #
      # Each registers itself in the processes table, sends heartbeats from a timer thread, and
      # deregisters when it stops (releasing any jobs it still holds). #run blocks; #stop may be
      # called from another thread or a signal handler.
      #
      # @api private
      # @since 0.1.0
      module Processes
        # @api private
        # @since 0.1.0
        class Base
          # @api private
          # @since 0.1.0
          attr_reader :store, :logger, :id, :name, :supervisor_id

          # @param hooks [Hash{Symbol => Array<#call>}] called with the process on events such as
          #   :worker_start and :worker_stop (see Options::HOOKS)
          #
          # @api private
          # @since 0.1.0
          def initialize(store:, logger:, heartbeat_interval: 60, supervisor_id: nil, hooks: {})
            @store = store
            @logger = logger
            @hooks = hooks
            @heartbeat_interval = heartbeat_interval
            @supervisor_id = supervisor_id
            @name = "#{kind}-#{SecureRandom.hex(6)}"
            @sleeper = Runtime::Sleeper.new
            @stop_reader, @stop_writer = IO.pipe
            @stop_mutex = Mutex.new
            @stopped = false
          end

          # @api private
          # @since 0.1.0
          def kind
            self.class.name.split("::").last.downcase
          end

          # @api private
          # @since 0.1.0
          def run
            boot
            work
          ensure
            shutdown
          end

          # Safe to call from a trap handler or another thread.
          #
          # @api private
          # @since 0.1.0
          def stop
            @stop_writer.write_nonblock(".")
            @sleeper.wake_up
          rescue IO::WaitWritable, IOError, Errno::EPIPE
            @sleeper.wake_up
          end

          # @api private
          # @since 0.1.0
          def stopped?
            stopped_flag? || supervisor_gone?
          end

          # Called in a forked child: stop when the parent supervisor is gone (e.g. killed), so
          # children never linger as orphans.
          #
          # @api private
          # @since 0.1.0
          def watch_supervisor(pid)
            @supervisor_pid = pid
          end

          # @api private
          # @since 0.1.0
          def supervisor_gone?
            !@supervisor_pid.nil? && ::Process.ppid != @supervisor_pid
          end

          # @api private
          # @since 0.1.0
          def metadata
            {}
          end

          private

          # @api private
          # @since 0.3.0
          def stopped_flag?
            @stop_mutex.synchronize do
              return true if @stopped

              drain_stop_pipe
              @stopped
            end
          end

          # @api private
          # @since 0.3.0
          def drain_stop_pipe
            return if @stop_reader.closed?

            @stopped = true if @stop_reader.read_nonblock(16, exception: false).is_a?(String)
          rescue IOError
            nil
          end

          # @api private
          # @since 0.3.0
          def close_pipes
            reader, writer = @stop_mutex.synchronize do
              drain_stop_pipe
              [@stop_reader, @stop_writer]
            end
            safely_close(reader)
            safely_close(writer)
            safely_close(@sleeper)
          end

          # @api private
          # @since 0.3.0
          def safely_close(io)
            io.close unless io.respond_to?(:closed?) && io.closed?
          rescue IOError
            nil
          end

          # Wraps the database work of this process's timer threads. A supervisor that forks
          # overrides it, so it never forks while a timer is using a connection.
          #
          # @api private
          # @since 0.1.0
          def timer_work
            yield
          end

          # @api private
          # @since 0.1.0
          def boot
            @id = store.processes.register(
              kind: kind, name: name, pid: ::Process.pid, hostname: Socket.gethostname,
              supervisor_id: supervisor_id, metadata: metadata
            )
            @heartbeat = Runtime::Timer.new(@heartbeat_interval, on_error: method(:log_error)) {
              timer_work do
                # Our row is gone: another process pruned us, and failed our jobs. Stop.
                stop unless store.processes.heartbeat(@id)
                stop if supervisor_gone?
              end
            }.start
            Jobs::Logging.info(logger, "process started", process: name, pid: ::Process.pid)
            run_hooks(:start)
          end

          # @api private
          # @since 0.1.0
          def work
            raise(NotImplementedError)
          end

          # @api private
          # @since 0.1.0
          def shutdown
            run_hooks(:stop) if @id
            @heartbeat&.stop
            store.processes.deregister(@id) if @id
            Jobs::Logging.info(logger, "process stopped", process: name)
          rescue StandardError => exception
            log_error(exception)
          ensure
            close_pipes
          end

          # Hook errors are logged, never raised: a broken hook must not stop job processing.
          #
          # @api private
          # @since 0.1.0
          def run_hooks(event)
            Array(@hooks[:"#{kind}_#{event}"]).each do |hook|
              hook.call(self)
            rescue StandardError => exception
              log_error(exception)
            end
          end

          # @api private
          # @since 0.1.0
          def log_error(error)
            Jobs::Logging.error(logger, "process error", process: name, error: error.class.name, message: error.message)
          end
        end

        # Repeats #poll until stopped, sleeping for the number of seconds it returns.
        #
        # @api private
        # @since 0.1.0
        class Poller < Base
          # @api private
          # @since 0.1.0
          def initialize(polling_interval:, **)
            super(**)
            @polling_interval = polling_interval
          end

          private

          # @api private
          # @since 0.1.0
          def work
            until stopped?
              delay =
                begin
                  poll
                rescue StandardError => exception
                  # A database blip should not kill the process; try again after a pause.
                  log_error(exception)
                  [@polling_interval, 1].max
                end
              @sleeper.sleep(delay)
            end
          end
        end

        # Claims ready jobs from its queues and runs them on a thread pool.
        #
        # Its run monitor reports runs that hang (see Mankai::Jobs::Runtime::RunMonitor). With
        # `on_hung: :restart` it also records the hung jobs as failed with JobHungError, through
        # their retry rules, and stops gracefully, so the supervisor starts a fresh process. A hung
        # thread is never interrupted: only the process exit ends it.
        #
        # @api private
        # @since 0.1.0
        class Worker < Poller
          # Sleep used while every thread is busy; a finishing job wakes the worker earlier.
          #
          # @api private
          # @since 0.1.0
          BUSY_SLEEP = 600

          # @api private
          # @since 0.1.0
          attr_reader :queues

          # @param reloader [Mankai::Jobs::Reloader, nil] reloads changed code between jobs
          # @param transaction_store [Store, nil] store on the app's connection, used to finish
          #   transactional jobs in the same transaction as their own writes
          # @param wakeup [Wakeup::Mechanism] ends the worker's sleep when jobs on its queues become ready
          # @param fallback_polling_interval [Numeric] seconds between polls while other processes'
          #   jobs wake this worker
          #
          # @api private
          # @since 0.1.0
          def initialize(
            queues:, threads:, runner:, shutdown_timeout: 5, reloader: nil, transaction_store: nil, hung_after: 3600,
            hung_grace: 60, on_hung: :report, wakeup: Wakeup::NONE,
            fallback_polling_interval: nil, **
          )
            super(**)
            @hung_after = hung_after
            @hung_grace = hung_grace
            @on_hung = on_hung
            @wakeup = wakeup
            @fallback_polling_interval = fallback_polling_interval || @polling_interval
            @reloader = reloader
            @transaction_store = transaction_store
            @queues = Array(queues).map(&:to_s).freeze
            @threads = threads
            @runner = runner
            @shutdown_timeout = shutdown_timeout
          end

          # @api private
          # @since 0.1.0
          def metadata
            {queues: queues, threads: @threads}
          end

          private

          # @api private
          # @since 0.1.0
          def boot
            super
            @pool = Runtime::ThreadPool.new(@threads, on_idle: -> { @sleeper.wake_up }, on_error: method(:log_error))
            @subscription = @wakeup.listen(
              queues, process_id: id, events: store.database, wake: -> { @sleeper.wake_up }
            )
            @monitor = Runtime::RunMonitor.new(
              instrumenter: @runner.instrumenter, error_reporter: @runner.error_reporter, logger: logger,
              hung_after: @hung_after, hung_grace: @hung_grace,
              on_hung: (method(:restart_for) if @on_hung == :restart)
            ).start
          end

          # Gives up on hung runs: records them through their retry rules, then stops like on TERM.
          # Their threads keep running until the process exits; their late results are ignored,
          # because this process no longer holds their claims.
          #
          # @api private
          # @since 0.2.0
          def restart_for(envelopes)
            timer_work do
              store.rescue_claims_of(id, JobHungError.new("hung in #{name}; restarting"), uuids: envelopes.map(&:id))
            end
            Jobs::Logging.warn(logger, "worker restarting", process: name, hung_jobs: envelopes.size)
            stop
          end

          # @api private
          # @since 0.1.0
          def poll
            capacity = @pool.available_capacity
            return BUSY_SLEEP if capacity.zero?

            # Reload only with no job running, so no job sees half-reloaded code.
            @reloader.call if @reloader && !@pool.busy? && @reloader.changed?

            store.claim(queues, capacity, id).each { |record| @pool.post { perform(record) } }
            @pool.idle? ? idle_interval : BUSY_SLEEP
          end

          # Polling is only the fallback while other processes' jobs wake this worker.
          #
          # @api private
          # @since 0.2.0
          def idle_interval
            @subscription.cross_process? ? @fallback_polling_interval : @polling_interval
          end

          # @api private
          # @since 0.1.0
          def perform(record)
            # Resumable jobs pause at their next checkpoint once this worker is stopping.
            envelope = record.to_envelope
            run = -> { @runner.call(envelope, interrupted: -> { stopped? }, monitor: @monitor) }

            if transactional?(envelope)
              perform_transactional(record, run)
            else
              store.finish(record, run.call, process_id: id, claim_id: record.claim_id)
            end
          rescue StandardError => exception
            # The job may have run, but its outcome could not be recorded while this process still
            # holds the claim, so nothing else will recover it. Stop and let the supervisor start
            # a fresh process; deregistering releases the claim so the job runs again.
            log_error(exception)
            stop
          end

          # @api private
          # @since 0.3.0
          def transactional?(envelope)
            !@transaction_store.nil? && @runner.respond_to?(:transactional?) && @runner.transactional?(envelope)
          end

          # @api private
          # @since 0.3.0
          def perform_transactional(record, run)
            outcome, finished = @transaction_store.finish_within_transaction(
              record, process_id: id, claim_id: record.claim_id, &run
            )
            return if finished || outcome.nil? || outcome.succeeded?

            store.finish(record, outcome, process_id: id, claim_id: record.claim_id)
          end

          # @api private
          # @since 0.1.0
          def shutdown
            @subscription&.stop
            if @pool
              @pool.shutdown
              @pool.wait_for_termination(@shutdown_timeout)
            end
            @monitor&.stop
            super
          end
        end

        # Moves due scheduled jobs (including retries) to ready, runs concurrency maintenance, and
        # deletes jobs past their queue's retention for their state.
        #
        # @api private
        # @since 0.1.0
        class Dispatcher < Poller
          # @api private
          # @since 0.1.0
          def initialize(batch_size: 500, concurrency_maintenance_interval: 600, retention: {},
                         retention_interval: 600, **)
            super(**)
            @batch_size = batch_size
            @maintenance_interval = concurrency_maintenance_interval
            @retention = retention
            @retention_interval = retention_interval
          end

          # @api private
          # @since 0.1.0
          def metadata
            {batch_size: @batch_size}
          end

          private

          # @api private
          # @since 0.1.0
          def boot
            super
            @maintenance = Runtime::Timer.new(@maintenance_interval, on_error: method(:log_error)) {
              store.concurrency_maintenance
              store.release_unique_keys(batch_size: @batch_size)
            }.start
            if Retention.deletes?(@retention)
              @cleanup = Runtime::Timer.new(@retention_interval, on_error: method(:log_error)) {
                store.admin.apply_retention(@retention)
              }.start
            end
          end

          # @api private
          # @since 0.1.0
          def poll
            # A full batch means more may be due: go again right away.
            store.dispatch_scheduled(batch_size: @batch_size) >= @batch_size ? 0 : @polling_interval
          end

          # @api private
          # @since 0.1.0
          def shutdown
            @maintenance&.stop
            @cleanup&.stop
            super
          end
        end

        # Enqueues recurring tasks when they are due. Several schedulers may run at once; the
        # recurring_runs table makes sure each run is enqueued once.
        #
        # @api private
        # @since 0.1.0
        class Scheduler < Base
          # Upper bound on one sleep, so clock changes are noticed.
          #
          # @api private
          # @since 0.1.0
          MAX_SLEEP = 60

          # @param tasks [Array<Recurring::Task>] tasks from configuration
          # @param dynamic [Boolean] also run tasks added at runtime (Store#schedule_recurring),
          #   reloaded every `reload_interval` seconds
          #
          # @api private
          # @since 0.1.0
          def initialize(tasks:, builder:, clock: -> { Time.now.utc }, dynamic: false, reload_interval: 5, **)
            super(**)
            @static = tasks
            @builder = builder
            @clock = clock
            @dynamic = dynamic
            @reload_interval = reload_interval
            @last_dynamic_tasks = {}
          end

          # @api private
          # @since 0.1.0
          def metadata
            {tasks: @static.map(&:key), dynamic: @dynamic}
          end

          private

          # @api private
          # @since 0.1.0
          def work
            next_runs = {} # task key => [task, next run time]
            reloaded_at = nil

            until stopped?
              now = @clock.call
              if reloaded_at.nil? || now - reloaded_at >= @reload_interval
                reschedule(next_runs, current_tasks, now)
                reloaded_at = now
              end

              enqueue_due(next_runs, now)
              sleep_until_next(next_runs, reloaded_at)
            end
          end

          # New or changed tasks get a fresh next run; removed tasks are forgotten.
          #
          # @api private
          # @since 0.1.0
          def reschedule(next_runs, tasks, now)
            next_runs.select! { |key, (task, _)| tasks[key] && same_task?(tasks[key], task) }
            tasks.each_value { |task| next_runs[task.key] ||= [task, task.next_time(now)] }
          end

          # @api private
          # @since 0.1.0
          def enqueue_due(next_runs, now)
            next_runs.each do |key, (task, run_at)|
              next if run_at > now

              enqueue(task, run_at)
              # Runs missed while we were not running are skipped, not backfilled.
              next_runs[key] = [task, task.next_time(now)]
            end
          end

          # @api private
          # @since 0.1.0
          def sleep_until_next(next_runs, reloaded_at)
            earliest = next_runs.values.map(&:last).min
            wake_at = [earliest, (@dynamic ? reloaded_at + @reload_interval : nil)].compact.min
            @sleeper.sleep(wake_at ? (wake_at - @clock.call).clamp(0.01, MAX_SLEEP) : MAX_SLEEP)
          end

          # Compares definitions (parsed schedules are compared by their source text).
          #
          # @api private
          # @since 0.1.0
          def same_task?(one, other)
            one.to_h.except(:cron) == other.to_h.except(:cron)
          end

          # Configured tasks win over runtime tasks with the same key.
          #
          # @api private
          # @since 0.1.0
          def current_tasks
            tasks = @dynamic ? dynamic_tasks : {}
            @static.each { |task| tasks[task.key] = task }
            tasks
          end

          # @api private
          # @since 0.1.0
          def dynamic_tasks
            loaded = store.recurring_tasks.definitions.each_with_object({}) do |(key, definition), tasks|
              tasks[key] = Recurring.build(key => definition).first
            rescue ConfigurationError => exception
              Jobs::Logging.error(logger, "skipping recurring task", task: key, message: exception.message)
            end
            @last_dynamic_tasks = loaded
            loaded.dup
          rescue StandardError => exception
            log_error(exception)
            @last_dynamic_tasks.dup
          end

          # @api private
          # @since 0.1.0
          def enqueue(task, run_at)
            built = @builder.call(task.job, task.args, **task.enqueue_options)
            if built.failure?
              Jobs::Logging.error(
                logger, "recurring task not enqueued",
                task: task.key, failure: built.failure.inspect
              )
              return
            end

            if store.push_recurring(built.value!, task_key: task.key, run_at: run_at)
              Jobs::Logging.info(logger, "enqueued recurring task", task: task.key, run_at: run_at)
            end
          rescue StandardError => exception
            log_error(exception)
          end
        end
      end
    end
  end
end
