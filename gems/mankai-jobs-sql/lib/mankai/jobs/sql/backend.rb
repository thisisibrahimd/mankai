# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # The SQL backend: stores jobs through a Store and runs them with a Supervisor.
      #
      # Besides the Backend contract it exposes admin operations (queues, pause/resume, retry or
      # discard failed jobs, runtime recurring tasks, counts) for consoles, dashboards and tasks.
      #
      # Those admin methods only forward to Store, Admin and RecurringTasks. That is on purpose:
      # this class is the public entry point, and the classes behind it are private, so they can
      # change without breaking apps.
      #
      # @api public
      # @since 0.1.0
      class Backend
        include Jobs::Backend

        # @api private
        # @since 0.1.0
        attr_reader :store, :options

        # @param store [Store] used to enqueue and for admin; shares the app's connection, so
        #   enqueuing can join the caller's transaction
        # @param process_store [Store, nil] used by worker processes; may use a separate connection
        #   pool (e.g. one that does not log polling queries)
        # @param process_store_builder [#call, nil] builds the process store lazily on first worker use
        # @param wakeup [Wakeup::Mechanism] wakes workers when jobs become ready; the stores signal
        #   the same one
        #
        # @api public
        # @since 0.1.0
        def initialize(store:, runner:, builder:, logger:, process_store: nil, process_store_builder: nil,
                       recurring: [], clock: -> { Time.now.utc }, options: Options.call({}), wakeup: Wakeup::NONE)
          @store = store
          @wakeup = wakeup
          @injected_process_store = process_store
          @process_store = process_store || (store unless process_store_builder)
          @process_store_pid = @process_store ? Process.pid : nil
          @process_store_builder = process_store_builder
          @process_store_mutex = Mutex.new
          @runner = runner
          @builder = builder
          @recurring = recurring
          @logger = logger
          @clock = clock
          @options = options
        end

        # @api private
        # @since 0.1.0
        def process_store
          return @injected_process_store if @injected_process_store

          pid = Process.pid
          existing = @process_store_mutex.synchronize { @process_store if @process_store_pid == pid }
          return existing if existing
          return @store unless @process_store_builder

          claim_process_store(@process_store_builder.call, pid)
        end

        # The Sequel::Database on which transactional jobs commit: the app's gateway database,
        # never the silent polling copy or a wake-up listener connection.
        #
        # @return [Sequel::Database]
        #
        # @api private
        # @since 0.3.0
        def transaction_database
          store.db
        end

        # The configured `in_transaction` mode (`:join`, `:after_commit`, or `:raise`).
        #
        # @return [Symbol]
        #
        # @api private
        # @since 0.3.0
        def in_transaction_mode
          store.in_transaction
        end

        # The configured `on_hung` mode (`:report` or `:restart`).
        #
        # @return [Symbol]
        #
        # @api private
        # @since 0.3.0
        def on_hung_mode
          options[:on_hung] || Options::DEFAULTS[:on_hung]
        end

        # @api public
        # @since 0.1.0
        def push(envelope)
          push_many([envelope]).first
        end

        # @api public
        # @since 0.1.0
        def push_many(envelopes)
          store.push_many(envelopes)
        end

        # @api public
        # @since 0.1.0
        def push_recurring(envelope, task_key:, run_at:)
          store.push_recurring(envelope, task_key: task_key, run_at: run_at)
        end

        # Runs the configured processes until a signal stops them. Blocks.
        #
        # @param mode [:fork, :async]
        # @param only [Array<Symbol>, nil] process kinds to run (:worker, :dispatcher, :scheduler)
        # @param reloader [Mankai::Jobs::Reloader, nil] reloads changed code in workers (development)
        #
        # @api public
        # @since 0.1.0
        def run(mode: :fork, only: nil, reloader: nil)
          supervisor(mode: mode, only: only, reloader: reloader).run_with_signals
        end

        # Builds a supervisor without starting it (call #run, and #stop from another thread).
        #
        # @api public
        # @since 0.1.0
        def supervisor(mode: :async, only: nil, reloader: nil)
          worker_store = process_store
          build = ->(spec, supervisor_id:) { build_process(spec, supervisor_id: supervisor_id, reloader: reloader) }
          Supervisor.new(
            specs: specs(only), build: build, mode: mode,
            shutdown_timeout: options[:shutdown_timeout], alive_threshold: options[:alive_threshold],
            fork_boot_timeout: options[:fork_boot_timeout],
            store: worker_store, logger: @logger, heartbeat_interval: options[:heartbeat_interval],
            hooks: options[:hooks], databases: [store.db, worker_store.db]
          )
        end

        # @param queue [String, nil] only this queue
        #
        # @api public
        # @since 0.1.0
        def clear_finished(older_than:, queue: nil, batch_size: 500)
          store.admin.clear_finished(older_than: older_than, queue: queue, batch_size: batch_size)
        end

        # Deletes failed jobs that last failed before `older_than`. A job retried by hand that
        # failed again counts from its latest failure.
        #
        # @param queue [String, nil] only this queue
        # @return [Integer] how many jobs were deleted
        #
        # @api public
        # @since 0.2.0
        def clear_failed(older_than:, queue: nil, batch_size: 500)
          store.admin.clear_failed(older_than: older_than, queue: queue, batch_size: batch_size)
        end

        # Deletes jobs older than each queue's retention for their state (the `retention` option).
        # Dispatchers do this every `retention_interval` seconds.
        #
        # @api public
        # @since 0.1.0
        def apply_retention
          store.admin.apply_retention(options[:retention])
        end

        # One job by id, whatever its state, with its recorded output or error.
        #
        # @api public
        # @since 0.1.0
        def job(id)
          store.admin.job(id)
        end

        # @return [Array<Hash>] {name:, size:, latency:, paused:} per queue
        #
        # @api public
        # @since 0.1.0
        def queues
          store.admin.queues
        end

        # @api public
        # @since 0.1.0
        def clear_queue(queue)
          store.admin.clear_queue(queue)
        end

        # @api public
        # @since 0.1.0
        def pause(queue)
          store.admin.pause(queue)
        end

        # @api public
        # @since 0.1.0
        def resume(queue)
          store.admin.resume(queue)
        end

        # @api public
        # @since 0.1.0
        def failed_jobs(limit: 100)
          store.admin.failed_jobs(limit: limit)
        end

        # Retries failed jobs. Pass job ids: the UUIDs that `job(id)` takes and `failed_jobs`
        # returns as :uuid. Record ids (Integers, :id in `failed_jobs`) work too.
        #
        # @return [Integer] how many jobs were retried
        #
        # @api public
        # @since 0.1.0
        def retry_failed(*job_ids)
          store.admin.retry_failed(job_ids.flatten)
        end

        # Deletes failed jobs. Takes the same ids as #retry_failed.
        #
        # @return [Integer] how many jobs were deleted
        #
        # @api public
        # @since 0.1.0
        def discard_failed(*job_ids)
          store.admin.discard_failed(job_ids.flatten)
        end

        # Recurring tasks added at runtime (needs `dynamic_recurring_tasks: true` to run).
        #
        # @api public
        # @since 0.1.0
        def schedule_recurring(key, **definition)
          store.recurring_tasks.add(Recurring.build(key.to_s => definition).first)
        end

        # @api public
        # @since 0.1.0
        def unschedule_recurring(key)
          store.recurring_tasks.remove(key)
        end

        # @api public
        # @since 0.1.0
        def counts
          store.admin.counts
        end

        # @api public
        # @since 0.1.0
        def close
          built = @process_store_mutex.synchronize do
            owned = @process_store if @process_store_pid == Process.pid
            @process_store = nil
            @process_store_pid = nil
            owned
          end
          # The app's connection belongs to its db provider; only a pool of our own is ours to close.
          built.db.disconnect if built && !built.db.equal?(store.db)
        end

        private

        # @api private
        # @since 0.1.0
        def specs(only)
          specs = []
          options[:workers].each do |worker|
            worker[:processes].times { specs << Supervisor::Spec.new(:worker, worker.except(:processes)) }
          end
          options[:dispatchers].each { |dispatcher| specs << Supervisor::Spec.new(:dispatcher, dispatcher) }
          scheduler = options[:scheduler] && (@recurring.any? || options[:dynamic_recurring_tasks])
          specs << Supervisor::Spec.new(:scheduler, {}) if scheduler
          only ? specs.select { |spec| only.include?(spec.kind) } : specs
        end

        # @api private
        # @since 0.1.0
        def build_process(spec, supervisor_id:, reloader:)
          common = {
            store: process_store, logger: @logger, heartbeat_interval: options[:heartbeat_interval],
            supervisor_id: supervisor_id, hooks: options[:hooks]
          }
          case spec.kind
          when :worker then build_worker(spec, common, reloader)
          when :dispatcher
            Processes::Dispatcher.new(
              **common, **spec.options, retention: options[:retention], retention_interval: options[:retention_interval]
            )
          when :scheduler
            Processes::Scheduler.new(
              **common, tasks: @recurring, builder: @builder, clock: @clock,
              dynamic: options[:dynamic_recurring_tasks], reload_interval: options[:recurring_reload_interval]
            )
          end
        end

        # @api private
        # @since 0.2.0
        def build_worker(spec, common, reloader)
          Processes::Worker.new(
            **common, **spec.options, **options.slice(:shutdown_timeout, :hung_after, :hung_grace, :on_hung),
            runner: @runner, reloader: reloader, wakeup: @wakeup,
            # Transactional jobs finish on the app's own connection, which their writes use.
            transaction_store: store
          )
        end

        # @api private
        # @since 0.3.0
        def claim_process_store(built, pid)
          winner, loser = @process_store_mutex.synchronize do
            if @process_store && @process_store_pid == pid
              [@process_store, built]
            else
              @process_store = built
              @process_store_pid = pid
              [built, nil]
            end
          end
          loser.db.disconnect if loser && !loser.db.equal?(store.db)
          winner
        end
      end
    end
  end
end
