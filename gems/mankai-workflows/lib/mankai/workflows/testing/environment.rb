# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    module Testing
      # In-memory workflow test environment with inline execution, virtual clock time skipping,
      # and activity stubbing. Requires no database, worker threads, or real `sleep`.
      #
      # @api public
      # @since 0.1.0
      class Environment
        include Dry::Monads[:result]

        # Sentinel distinguishing omitted stub value from explicit `nil`.
        #
        # @api private
        # @since 0.1.0
        UNSET = Object.new.freeze

        # @return [Client]
        #
        # @api public
        # @since 0.1.0
        attr_reader :client

        # @return [Stores::Memory]
        #
        # @api public
        # @since 0.1.0
        attr_reader :store

        # @return [Engine::Executor]
        #
        # @api private
        # @since 0.1.0
        attr_reader :executor

        # @param workflows [Hash{String => Class<Workflow>, Workflow}] workflow type => class or instance
        # @param activities [Hash{String => Class<Activity>, Activity}] activity key => class or instance
        # @param start_time [Time] initial virtual UTC clock time
        # @param guard_calls [Boolean] enable illegal-call TracePoint guard (default: true in tests)
        # @param notifications [Object, nil] optional dry-monitor notifications bus
        # @param logger [Object, nil]
        # @param store [Object, nil] custom store adapter (defaults to {Stores::Memory})
        # @param codec [#encode, #decode] payload codec (defaults to {Codec::IDENTITY})
        # @param search_attributes [Hash] declared search attribute types
        # @param client_interceptors [Array<#call>]
        # @param workflow_interceptors [Array<#call>]
        # @param activity_interceptors [Array<#call>]
        # @param id_delimiter [String]
        # @param history_warn_events [Integer]
        # @param history_max_events [Integer]
        # @param max_concurrent_futures [Integer]
        # @param max_child_depth [Integer]
        # @param max_continuations [Integer]
        # @param max_carried_signals [Integer]
        # @param continue_as_new_threshold [Integer]
        # @param max_update_wait [Numeric]
        # @param monotonic_clock [#call, nil]
        # @param sleeper [#call, nil]
        # @param random [Random]
        #
        # @api public
        # @since 0.1.0
        def initialize(
          workflows: {},
          activities: {},
          start_time: Time.utc(2026, 6, 1, 12, 0, 0),
          guard_calls: true,
          notifications: nil,
          logger: nil,
          store: nil,
          codec: Codec::IDENTITY,
          search_attributes: {},
          client_interceptors: [],
          workflow_interceptors: [],
          activity_interceptors: [],
          id_delimiter: IDs::DEFAULT_DELIMITER,
          history_warn_events: Engine::Executor::DEFAULT_HISTORY_WARN_EVENTS,
          history_max_events: Engine::Executor::DEFAULT_HISTORY_MAX_EVENTS,
          max_concurrent_futures: Engine::Context::DEFAULT_MAX_CONCURRENT_FUTURES,
          max_child_depth: Engine::Context::DEFAULT_MAX_CHILD_DEPTH,
          max_continuations: Engine::Executor::DEFAULT_MAX_CONTINUATIONS,
          max_carried_signals: Engine::Executor::DEFAULT_MAX_CARRIED_SIGNALS,
          continue_as_new_threshold: Engine::Context::DEFAULT_CONTINUE_AS_NEW_THRESHOLD,
          max_update_wait: Engine::Executor::DEFAULT_MAX_UPDATE_WAIT,
          monotonic_clock: nil,
          sleeper: nil,
          random: Random.new(1)
        )
          init_harness_state(start_time, workflows, activities)
          init_infrastructure(store: store, codec: codec, id_delimiter: id_delimiter, notifications: notifications)
          @executor = Engine::Executor.new(
            store: @store,
            registry: @registry,
            dispatcher: @dispatcher,
            ids: @ids,
            instrumenter: @instrumenter,
            logger: logger,
            clock: -> { @clock_time },
            monotonic_clock: monotonic_clock || -> { @monotonic_time },
            sleeper: sleeper || method(:default_sleeper),
            guard_calls: guard_calls,
            history_warn_events: history_warn_events,
            history_max_events: history_max_events,
            max_concurrent_futures: max_concurrent_futures,
            max_child_depth: max_child_depth,
            max_continuations: max_continuations,
            max_carried_signals: max_carried_signals,
            continue_as_new_threshold: continue_as_new_threshold,
            max_update_wait: max_update_wait,
            search_attributes: search_attributes,
            client_interceptors: client_interceptors,
            workflow_interceptors: workflow_interceptors,
            activity_interceptors: activity_interceptors,
            random: random
          )
          @client = Client.new(executor: @executor)
        end

        # Current virtual UTC clock time.
        #
        # @return [Time]
        #
        # @api public
        # @since 0.1.0
        def now
          @clock_time
        end

        # Returns a copy of every job enqueued through this environment's dispatcher.
        #
        # @return [Array<Hash>]
        #
        # @api public
        # @since 0.1.0
        def enqueued_jobs
          @enqueued_history.map(&:dup)
        end

        # Replaces an activity key with a block or fixed return value / Result.
        #
        # @param key [String]
        # @param value [Object] fixed return value or `Dry::Monads::Result`
        # @return [void]
        #
        # @api public
        # @since 0.1.0
        def stub_activity(key, value = UNSET, &block)
          impl =
            if block
              handler = block
              Class.new(Activity) do
                define_method(:call) { |**kwargs| kwargs.empty? ? handler.call : handler.call(**kwargs) }
              end.new
            elsif !value.equal?(UNSET)
              fixed = value
              Class.new(Activity) do
                define_method(:call) { |**| fixed }
              end.new
            else
              raise ArgumentError, "stub_activity requires a value or block"
            end

          @container[key.to_s] = impl
          nil
        end

        # Starts a workflow and drains due tasks inline until the workflow completes or waits.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def start(type, **options)
          result = @client.start(type, **options)
          drain! if result.success?
          result
        end

        # Retries a closed workflow and drains due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def retry(workflow_id, **options)
          result = @client.retry(workflow_id, **options)
          drain! if result.success?
          result
        end

        # Delivers a signal and drains due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def signal(workflow_id, name, data = nil)
          result = @client.signal(workflow_id, name, data)
          drain! if result.success?
          result
        end

        # Starts (if needed) and signals a workflow, draining due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def signal_with_start(type, **options)
          result = @client.signal_with_start(type, **options)
          drain! if result.success?
          result
        end

        # Evaluates a read-only query.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def query(workflow_id, name, *args, **kwargs)
          @client.query(workflow_id, name, *args, **kwargs)
        end

        # Sends a validated synchronous update to an open workflow.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def update(workflow_id, name, data: {}, update_id: nil, wait: nil)
          @client.update(workflow_id, name, data: data, update_id: update_id, wait: wait)
        end

        # Fetches an accepted update's stored outcome by `update_id`.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def fetch_update(update_id)
          @client.fetch_update(update_id)
        end

        # Suspends an open workflow run.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def suspend(workflow_id)
          @client.suspend(workflow_id)
        end

        # Resumes a suspended workflow run and drains due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def resume(workflow_id)
          result = @client.resume(workflow_id)
          drain! if result.success?
          result
        end

        # Completes an async activity externally and drains due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def complete_activity(token, result = nil)
          res = @client.complete_activity(token, result)
          drain! if res.success?
          res
        end

        # Fails an async activity externally and drains due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def fail_activity(token, problem)
          res = @client.fail_activity(token, problem)
          drain! if res.success?
          res
        end

        # Requests cancellation and drains due tasks inline.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def cancel(workflow_id, reason: nil)
          result = @client.cancel(workflow_id, reason: reason)
          drain! if result.success?
          result
        end

        # Terminates a workflow immediately.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def terminate(workflow_id, reason: nil)
          @client.terminate(workflow_id, reason: reason)
        end

        # Describes the latest run for `workflow_id`.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def describe(workflow_id)
          @client.describe(workflow_id)
        end

        # Returns the history events for `workflow_id`.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def history(workflow_id, run_id: nil)
          @client.history(workflow_id, run_id: run_id)
        end

        # Lists workflow runs with optional `type`, `status`, and `where:` filters.
        #
        # @return [Dry::Monads::Result]
        #
        # @api public
        # @since 0.1.0
        def list(**options)
          @client.list(**options)
        end

        # Advances the virtual clock by `seconds`, firing all due timers, retries, and watchdogs in
        # chronological order with no real waiting.
        #
        # @param seconds [Numeric]
        # @return [Time]
        #
        # @api public
        # @since 0.1.0
        def advance_time(seconds)
          unless (seconds.is_a?(Integer) || seconds.is_a?(Float)) && seconds.finite? && seconds >= 0
            raise ArgumentError, "seconds must be a finite non-negative number, got #{seconds.inspect}"
          end

          advance_to(@clock_time + seconds.to_f)
        end

        # Advances the virtual clock to `target_time`, firing every job due at or before it in
        # chronological order.
        #
        # @param target_time [Time]
        # @return [Time]
        #
        # @api public
        # @since 0.1.0
        def advance_to(target_time)
          target = target_time.getutc
          raise ArgumentError, "Cannot move virtual clock backwards" if target < @clock_time

          loop do
            next_due = next_scheduled_job_up_to(target)
            break unless next_due

            @clock_time = next_due[:at] if next_due[:at] > @clock_time
            drain!
          end

          @clock_time = target
          drain!
          @clock_time
        end

        # Drains all jobs currently due at or before {#now}.
        #
        # @return [Integer] number of jobs executed
        #
        # @api public
        # @since 0.1.0
        def drain!
          executed = 0
          loop do
            job = pop_next_due_job
            break unless job

            execute_job(job)
            executed += 1
          end
          executed
        end

        private

        # @api private
        # @since 0.1.0
        def register_initial_components(workflows, activities)
          workflows.each do |type, wf|
            key = "workflows.#{type}"
            @workflow_map[type.to_s] = key
            @container[key] = wf.is_a?(Class) ? wf.new : wf
          end
          activities.each do |key, act|
            @container[key.to_s] = act.is_a?(Class) ? act.new : act
          end
        end

        # @api private
        # @since 0.1.0
        def enqueue_job(job_key, args, **options)
          at =
            if options[:at]
              options[:at].getutc
            elsif options[:wait]
              @clock_time + options[:wait].to_f
            else
              @clock_time
            end

          @job_seq += 1
          entry = {
            job_key: job_key.to_s,
            args: Values.deep_dup(args),
            queue: options[:queue] || DEFAULT_QUEUE,
            priority: options.fetch(:priority, 0),
            at: at,
            seq: @job_seq
          }
          @pending_jobs << entry
          @enqueued_history << entry
          Success(entry)
        end

        # @api private
        # @since 0.1.0
        def next_scheduled_job_up_to(target)
          @pending_jobs
            .select { |job| job[:at] <= target }
            .min_by { |job| [job[:at], job[:priority], job[:seq]] }
        end

        # @api private
        # @since 0.1.0
        def pop_next_due_job
          due = next_scheduled_job_up_to(@clock_time)
          return nil unless due

          @pending_jobs.delete(due)
          due
        end

        # @api private
        # @since 0.1.0
        def execute_job(job)
          args = job[:args]
          case job[:job_key]
          when "mankai.workflows.task"
            @executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])
          when "mankai.workflows.activity_task"
            @executor.execute_activity_attempt(
              workflow_id: args[:workflow_id],
              run_id: args[:run_id],
              seq: args[:seq],
              attempt: args[:attempt],
              input: args[:input] || {}
            )
          when "mankai.workflows.timer_fired"
            @executor.fire_timer(
              workflow_id: args[:workflow_id],
              run_id: args[:run_id],
              seq: args[:seq],
              execution_timeout: args[:execution_timeout] == true
            )
          when "mankai.workflows.activity_watchdog"
            @executor.check_activity_timeout(
              workflow_id: args[:workflow_id],
              run_id: args[:run_id],
              seq: args[:seq],
              attempt: args[:attempt]
            )
          end
        end

        # @api private
        # @since 0.1.0
        def init_harness_state(start_time, workflows, activities)
          @clock_time = start_time.getutc
          @monotonic_time = 0.0
          @pending_jobs = []
          @enqueued_history = []
          @job_seq = 0
          @container = {}
          @workflow_map = {}
          register_initial_components(workflows, activities)
        end

        # @api private
        # @since 0.1.0
        def init_infrastructure(store:, codec:, id_delimiter:, notifications:)
          @store = store || Stores::Memory.new(codec: Codec.validate!(codec))
          @ids = IDs.new(delimiter: id_delimiter)
          @instrumenter = notifications ? Instrumenter.new(notifications) : Instrumenter::NULL
          @registry = Registry.new(workflows: @workflow_map, container: @container, validate_keys: true)
          @dispatcher = Engine::Dispatcher.new(enqueuer: method(:enqueue_job))
        end

        # @api private
        # @since 0.1.0
        def default_sleeper(seconds)
          drain!
          @monotonic_time += seconds.to_f
        end
      end
    end
  end
end
