# frozen_string_literal: true

require "digest"
require "dry/monads"

module Mankai
  module Workflows
    module Engine
      # Orchestrates durable workflow lifecycle transitions, task execution, timers, signals,
      # queries, updates, child workflows, suspension, continue-as-new, cancellation, termination,
      # search attributes, interceptors, and activity execution.
      #
      # @api private
      # @since 0.1.0
      class Executor
        include Dry::Monads[:result]

        # Default history event threshold that publishes `mankai.workflows.history.large`.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_HISTORY_WARN_EVENTS = 10_000

        # Default history event threshold past which a run faults with `history_too_large`.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_HISTORY_MAX_EVENTS = 50_000

        # Default cap on chained continue-as-new runs per workflow id.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_MAX_CONTINUATIONS = 1_000

        # Default cap on unconsumed signals carried across continue-as-new.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_MAX_CARRIED_SIGNALS = 1_000

        # Default ceiling (seconds) for synchronous `Client#update` polling.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_MAX_UPDATE_WAIT = 60.0

        # Maximum allowed page size for {#list}.
        #
        # @api public
        # @since 0.1.0
        MAX_LIST_LIMIT = 500

        # Initial and maximum update poll backoff intervals in seconds.
        #
        # @api private
        # @since 0.1.0
        UPDATE_POLL_MIN = 0.05
        private_constant :UPDATE_POLL_MIN

        # @api private
        # @since 0.1.0
        UPDATE_POLL_MAX = 0.5
        private_constant :UPDATE_POLL_MAX

        # @return [Store]
        #
        # @api private
        # @since 0.1.0
        attr_reader :store

        # @return [Registry]
        #
        # @api private
        # @since 0.1.0
        attr_reader :registry

        # @return [IDs]
        #
        # @api private
        # @since 0.1.0
        attr_reader :ids

        # @return [Hash{String => Symbol}]
        #
        # @api private
        # @since 0.1.0
        attr_reader :search_attributes

        # @return [Array<#call>]
        #
        # @api private
        # @since 0.1.0
        attr_reader :client_interceptors

        # @param store [Store]
        # @param registry [Registry]
        # @param dispatcher [Dispatcher]
        # @param ids [IDs]
        # @param instrumenter [Instrumenter]
        # @param logger [Object, nil]
        # @param clock [#call]
        # @param monotonic_clock [#call]
        # @param sleeper [#call]
        # @param guard_calls [Boolean]
        # @param default_queue [String]
        # @param task_priority [Integer]
        # @param history_warn_events [Integer]
        # @param history_max_events [Integer]
        # @param max_concurrent_futures [Integer]
        # @param max_child_depth [Integer]
        # @param max_continuations [Integer]
        # @param max_carried_signals [Integer]
        # @param continue_as_new_threshold [Integer]
        # @param max_update_wait [Numeric]
        # @param search_attributes [Hash]
        # @param client_interceptors [Array<#call>]
        # @param workflow_interceptors [Array<#call>]
        # @param activity_interceptors [Array<#call>]
        # @param random [#rand]
        #
        # @api private
        # @since 0.1.0
        def initialize(
          store:,
          registry:,
          dispatcher:,
          ids: IDs.new,
          instrumenter: Instrumenter::NULL,
          logger: nil,
          clock: -> { Time.now.utc },
          monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
          sleeper: ->(seconds) { Kernel.sleep(seconds) },
          guard_calls: false,
          default_queue: DEFAULT_QUEUE,
          task_priority: DEFAULT_TASK_PRIORITY,
          history_warn_events: DEFAULT_HISTORY_WARN_EVENTS,
          history_max_events: DEFAULT_HISTORY_MAX_EVENTS,
          max_concurrent_futures: Context::DEFAULT_MAX_CONCURRENT_FUTURES,
          max_child_depth: Context::DEFAULT_MAX_CHILD_DEPTH,
          max_continuations: DEFAULT_MAX_CONTINUATIONS,
          max_carried_signals: DEFAULT_MAX_CARRIED_SIGNALS,
          continue_as_new_threshold: Context::DEFAULT_CONTINUE_AS_NEW_THRESHOLD,
          max_update_wait: DEFAULT_MAX_UPDATE_WAIT,
          search_attributes: {},
          client_interceptors: [],
          workflow_interceptors: [],
          activity_interceptors: [],
          random: Random.new
        )
          @store = store
          @registry = registry
          @dispatcher = dispatcher
          @ids = ids
          @instrumenter = instrumenter
          @logger = logger
          @clock = clock
          @monotonic_clock = monotonic_clock
          @sleeper = sleeper
          @default_queue = default_queue
          @task_priority = task_priority
          @history_warn_events = history_warn_events
          @history_max_events = history_max_events
          @max_continuations = max_continuations
          @max_carried_signals = max_carried_signals
          @max_update_wait = max_update_wait.to_f
          @search_attributes = SearchAttributes.validate_declarations!(search_attributes)
          @client_interceptors = client_interceptors.dup.freeze
          @workflow_interceptors = workflow_interceptors.dup.freeze
          @warned_history_mutex = Mutex.new
          @warned_history_runs = {}
          @replayer = Replayer.new(
            ids: ids,
            guard_calls: guard_calls,
            logger: logger,
            max_concurrent_futures: max_concurrent_futures,
            max_child_depth: max_child_depth,
            continue_as_new_threshold: continue_as_new_threshold,
            search_declarations: @search_attributes,
            clock: clock,
            activity_interceptors: activity_interceptors
          )
          @activity_runner = ActivityRunner.new(
            store: store,
            registry: registry,
            dispatcher: dispatcher,
            instrumenter: instrumenter,
            logger: logger,
            clock: clock,
            monotonic_clock: monotonic_clock,
            random: random,
            activity_interceptors: activity_interceptors
          )
        end

        # Starts a new workflow run inside the caller's transaction if one is open.
        #
        # @return [Dry::Monads::Result] Success(RunDescription) or Failure
        #
        # @api private
        # @since 0.1.0
        def start(
          type:,
          workflow_id: nil,
          input: {},
          id_conflict: :fail,
          id_reuse: :allow,
          queue: nil,
          execution_timeout: nil,
          memo: nil,
          search_attributes: nil,
          metadata: nil
        )
          qualified_type = @registry.qualify_workflow_type(type.to_s)
          workflow_result = @registry.resolve_workflow(qualified_type)
          return workflow_result if workflow_result.failure?

          workflow = workflow_result.value!
          validated_input = workflow.class.validate_input(input)
          return validated_input if validated_input.failure?

          wf_id_result = resolve_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          memo_result = validate_memo(memo)
          return memo_result if memo_result.failure?

          search_result = validate_start_search_attributes(search_attributes)
          return search_result if search_result.failure?

          meta_result = validate_metadata(metadata)
          return meta_result if meta_result.failure?

          create_and_enqueue_run(
            workflow: workflow,
            type: qualified_type,
            workflow_id: wf_id_result.value!,
            input: validated_input.value!,
            id_conflict: id_conflict,
            id_reuse: id_reuse,
            queue: queue,
            execution_timeout: execution_timeout,
            memo: memo_result.value!,
            search_attributes: search_result.value!,
            metadata: meta_result.value!
          )
        end

        # Starts a new run for a closed workflow id, reusing the latest run's input only when
        # `input` is omitted (`Client::UNSET`).
        #
        # @param workflow_id [String]
        # @param input [Hash, Object]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def retry_run(workflow_id:, input: Client::UNSET, metadata: nil)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          wf_id = wf_id_result.value!
          latest = @store.find_latest_run(wf_id)
          return Failure(:not_found) unless latest
          return Failure[:already_started, latest.run_id] if latest.open?

          effective_input = input.equal?(Client::UNSET) ? (latest.input || {}) : input
          start(
            type: latest.type,
            workflow_id: wf_id,
            input: effective_input,
            id_conflict: :fail,
            id_reuse: :allow,
            memo: latest.memo,
            metadata: metadata
          )
        end

        # Delivers a durable signal to an open run.
        #
        # @param workflow_id [String]
        # @param name [Symbol, String]
        # @param data [Object]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def signal(workflow_id:, name:, data: nil)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          wf_id = wf_id_result.value!
          @store.transaction do
            @store.with_open_run_lock(wf_id) do |open_run|
              return closed_or_not_found(wf_id) unless open_run

              append_validated_signal(open_run: open_run, name: name, data: data)
            end
          end
        end

        # Atomically starts a workflow if it has no open run and delivers a signal in one
        # transaction.
        #
        # @return [Dry::Monads::Result] Success([RunDescription, signal_id]) or Failure
        #
        # @api private
        # @since 0.1.0
        def signal_with_start(
          type:,
          workflow_id:,
          signal_name:,
          input: {},
          signal_data: nil,
          queue: nil,
          execution_timeout: nil,
          memo: nil,
          search_attributes: nil,
          metadata: nil
        )
          validated = validate_signal_with_start(
            type: type, workflow_id: workflow_id, input: input,
            signal_name: signal_name, signal_data: signal_data
          )
          return validated if validated.failure?

          memo_result = validate_memo(memo)
          return memo_result if memo_result.failure?

          search_result = validate_start_search_attributes(search_attributes)
          return search_result if search_result.failure?

          meta_result = validate_metadata(metadata)
          return meta_result if meta_result.failure?

          workflow, qualified_type, wf_id, norm_input, norm_sig = validated.value!
          @store.transaction do
            run_result = create_and_enqueue_run(
              workflow: workflow, type: qualified_type, workflow_id: wf_id, input: norm_input,
              id_conflict: :use_existing, id_reuse: :allow, queue: queue,
              execution_timeout: execution_timeout, memo: memo_result.value!,
              search_attributes: search_result.value!, metadata: meta_result.value!,
              enqueue_initial_task: false
            )
            return run_result if run_result.failure?

            @store.with_open_run_lock(wf_id) do |open_run|
              return Failure(:closed) unless open_run

              sig_id = record_signal_event(open_run: open_run, name: signal_name, normalized_data: norm_sig)
              Success([open_run, sig_id])
            end
          end
        end

        # Evaluates a read-only query against a run's committed history without mutating state.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def query(workflow_id:, name:, args: [], kwargs: {})
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          run = @store.find_latest_run(wf_id_result.value!)
          return Failure(:not_found) unless run

          workflow_result = @registry.resolve_workflow(run.type)
          return workflow_result if workflow_result.failure?

          history = @store.load_events(run.run_id)
          @replayer.query(
            workflow: workflow_result.value!,
            run: run,
            history: history,
            query_name: name,
            args: args,
            kwargs: kwargs
          )
        end

        # Sends a validated, durable synchronous update to an open workflow and polls monotonically
        # for its reply up to `wait` (capped at `@max_update_wait`).
        #
        # @param workflow_id [String]
        # @param name [Symbol, String]
        # @param data [Object]
        # @param update_id [String, nil]
        # @param wait [Numeric, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def update(workflow_id:, name:, data: {}, update_id: nil, wait: nil)
          prep = prepare_update_request(workflow_id: workflow_id, name: name, data: data, update_id: update_id)
          return prep if prep.failure?

          ctx = prep.value!
          effective_wait = resolve_update_wait(wait)
          existing = @store.find_update(update_id: ctx[:update_id], run_id: ctx[:open_run].run_id)
          if existing
            return resolve_existing_update(existing, ctx[:update_id], ctx[:request_digest], effective_wait)
          end

          val_result = validate_update_in_replay(ctx[:workflow], ctx[:open_run], name, ctx[:norm_data])
          return val_result if val_result.failure?

          accept_and_await_update(ctx, name, effective_wait)
        end

        # Fetches a previously accepted update's outcome by `update_id`.
        #
        # @param update_id [String]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def fetch_update(update_id:)
          upd_id_result = @ids.validate_update_id(update_id)
          return upd_id_result if upd_id_result.failure?

          record = @store.find_update(update_id: upd_id_result.value!)
          return Failure(:not_found) unless record

          format_update_record(record)
        end

        # Suspends an open workflow run so tasks exit early and queued activities are held.
        #
        # @param workflow_id [String]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def suspend(workflow_id:)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          wf_id = wf_id_result.value!
          @store.transaction do
            @store.with_open_run_lock(wf_id) do |open_run|
              return closed_or_not_found(wf_id) unless open_run
              return Success(open_run) if @store.suspended?(workflow_id: wf_id)

              updated = @store.set_suspended(
                workflow_id: wf_id,
                suspended: true,
                status: Status::SUSPENDED,
                updated_at: utc_now
              )
              @store.after_commit do
                @instrumenter.publish("workflow.suspended") { run_payload(updated) }
                @instrumenter.publish("workflow.status_changed") do
                  run_payload(updated, from: open_run.status, to: Status::SUSPENDED)
                end
              end
              Success(updated)
            end
          end
        end

        # Resumes a suspended workflow run, re-enqueueing held activities and a workflow task.
        #
        # @param workflow_id [String]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def resume(workflow_id:)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          wf_id = wf_id_result.value!
          @store.transaction do
            @store.with_open_run_lock(wf_id) do |open_run|
              return closed_or_not_found(wf_id) unless open_run
              return Success(open_run) unless @store.suspended?(workflow_id: wf_id)

              released = @store.release_held_activities(run_id: open_run.run_id)
              next_status = @store.open_activities?(open_run.run_id) ? Status::RUNNING : Status::WAITING
              updated = @store.set_suspended(
                workflow_id: wf_id,
                suspended: false,
                status: next_status,
                updated_at: utc_now
              )
              re_enqueue_released_activities(open_run, released)
              enqueue_task_for_run(updated)
              @store.after_commit do
                @instrumenter.publish("workflow.resumed") { run_payload(updated) }
                @instrumenter.publish("workflow.status_changed") do
                  run_payload(updated, from: Status::SUSPENDED, to: next_status)
                end
              end
              Success(updated)
            end
          end
        end

        # Completes an async activity externally via its one-time token.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def complete_activity(token:, result: nil)
          @activity_runner.complete_by_token(token: token, result: result)
        end

        # Fails an async activity externally via its one-time token.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def fail_activity(token:, problem:)
          @activity_runner.fail_by_token(token: token, problem: problem)
        end

        # Requests graceful cancellation of an open run.
        #
        # @param workflow_id [String]
        # @param reason [String, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def cancel(workflow_id:, reason: nil)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          wf_id = wf_id_result.value!
          @store.transaction do
            @store.with_open_run_lock(wf_id) do |open_run|
              return closed_or_not_found(wf_id) unless open_run

              events = @store.load_events(open_run.run_id)
              return Success(open_run) if events.any? { |evt| evt.type == Events::WORKFLOW_CANCEL_REQUESTED }

              now = utc_now
              @store.append_events(
                open_run.run_id,
                [{type: Events::WORKFLOW_CANCEL_REQUESTED, data: {"reason" => reason&.to_s}, recorded_at: now}]
              )
              cancel_unshielded_activities(open_run: open_run, events: events, now: now)
              enqueue_task_for_run(open_run) unless @store.suspended?(workflow_id: wf_id)
              Success(open_run)
            end
          end
        end

        # Immediately terminates an open run as `cancelled` (`close_reason: "terminated"`)
        # without executing workflow code.
        #
        # @param workflow_id [String]
        # @param reason [String, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def terminate(workflow_id:, reason: nil)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          wf_id = wf_id_result.value!
          @store.transaction do
            @store.with_open_run_lock(wf_id) do |open_run|
              return closed_or_not_found(wf_id) unless open_run

              now = utc_now
              @store.append_events(
                open_run.run_id,
                [{type: Events::WORKFLOW_TERMINATED, data: {"reason" => reason&.to_s}, recorded_at: now}]
              )
              updated = @store.update_run(
                open_run.run_id,
                status: Status::CANCELLED,
                close_reason: "terminated",
                closed_at: now,
                updated_at: now
              )
              notify_parent_of_child_close(updated, now)
              schedule_parent_close_policies(updated)
              schedule_close_notifications(previous: open_run, updated: updated)
              Success(updated)
            end
          end
        end

        # Returns the latest {RunDescription} for `workflow_id`.
        #
        # @param workflow_id [String]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def describe(workflow_id:)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          run = @store.find_latest_run(wf_id_result.value!)
          run ? Success(run) : Failure(:not_found)
        end

        # Returns the ordered history events for a workflow's latest run or specific `run_id`.
        #
        # @param workflow_id [String]
        # @param run_id [String, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def history(workflow_id:, run_id: nil)
          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          target_run =
            if run_id
              run_id_result = @ids.validate_run_id(run_id)
              return run_id_result if run_id_result.failure?

              found = @store.find_run(run_id_result.value!)
              found && found.workflow_id == wf_id_result.value! ? found : nil
            else
              @store.find_latest_run(wf_id_result.value!)
            end
          return Failure(:not_found) unless target_run

          Success(@store.load_events(target_run.run_id))
        end

        # Lists runs newest first with bounded `limit`, optional `type`/`status`/`where:` filters,
        # and run-id cursor `after`.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def list(type: nil, status: nil, where: nil, limit: 50, after: nil)
          validate_list_limit!(limit)
          return Failure(:invalid_status) if status && !Status.valid?(status.to_s)

          cursor = resolve_list_cursor(after)
          return cursor if cursor.failure?

          filters_res = SearchAttributes.parse_filters(where, @search_attributes)
          return filters_res if filters_res.failure?

          qualified_type = type ? @registry.qualify_workflow_type(type.to_s) : nil
          Success(
            @store.list_runs(
              type: qualified_type,
              status: status&.to_s,
              filters: filters_res.value!,
              limit: limit,
              after: cursor.value!
            )
          )
        end

        # Executes one workflow task atomically: lock -> suspension check -> load -> replay ->
        # append -> enqueue -> update status -> after-commit notifications.
        #
        # @param workflow_id [String]
        # @param run_id [String]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def run_workflow_task(workflow_id:, run_id:)
          non_det = nil
          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              return Success(:noop) unless open_run && open_run.run_id == run_id && open_run.open?
              return Success(:suspended) if @store.suspended?(workflow_id: open_run.workflow_id)

              run_open_workflow_task(open_run) { |err| non_det = [open_run, err] }
            end
          end
        rescue NonDeterminismError
          publish_non_determinism(*non_det) if non_det
          raise
        end

        # @api private
        # @since 0.1.0
        def run_open_workflow_task(open_run)
          now = utc_now
          deadline = open_run.execution_deadline
          return fault_execution_timeout(open_run, now) if deadline && now >= deadline

          process_workflow_task(open_run, now)
        rescue NonDeterminismError => exception
          yield(exception)
          raise
        end

        # Delegates fenced activity attempt execution to {ActivityRunner}.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def execute_activity_attempt(workflow_id:, run_id:, seq:, attempt:, input:, time_limit: nil)
          @activity_runner.execute(
            workflow_id: workflow_id,
            run_id: run_id,
            seq: seq,
            attempt: attempt,
            input: input,
            time_limit: time_limit
          )
        end

        # Delegates activity timeout enforcement to {ActivityRunner}.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def check_activity_timeout(workflow_id:, run_id:, seq:, attempt:)
          @activity_runner.check_timeout(workflow_id: workflow_id, run_id: run_id, seq: seq, attempt: attempt)
        end

        # Fires a durable timer or triggers execution timeout enforcement.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def fire_timer(workflow_id:, run_id:, seq:, execution_timeout: false)
          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              return Success(:noop) unless open_run && open_run.run_id == run_id && open_run.open?

              now = utc_now
              return fire_execution_timeout_timer(open_run, now) if execution_timeout

              fire_durable_timer(open_run, seq, now)
            end
          end
        end

        private

        # @api private
        # @since 0.1.0
        def validate_memo(memo)
          return Success(nil) if memo.nil?

          res = Values.validate_and_normalize(memo, label: "memo", max_bytes: Values::MAX_PAYLOAD_BYTES)
          return Failure[:invalid_memo, res.failure] if res.failure?

          Success(res.value!)
        end

        # @api private
        # @since 0.1.0
        def validate_start_search_attributes(attrs)
          return Success(nil) if attrs.nil?

          res = SearchAttributes.normalize_attributes(attrs, @search_attributes)
          return Failure[:invalid_search_attribute, res.failure] if res.failure?

          Success(res.value!)
        end

        # @api private
        # @since 0.1.0
        def validate_metadata(metadata)
          return Success(nil) if metadata.nil?
          return Failure[:invalid_metadata, "metadata must be a Hash"] unless metadata.is_a?(Hash)

          res = Values.validate_and_normalize(metadata, label: "metadata")
          return Failure[:invalid_metadata, res.failure] if res.failure?

          Success(res.value!)
        end

        # @api private
        # @since 0.1.0
        def resolve_update_id(update_id)
          return Success(@ids.generate_update_id(time: utc_now)) if update_id.nil?

          @ids.validate_update_id(update_id)
        end

        # @api private
        # @since 0.1.0
        def resolve_update_wait(wait)
          return @max_update_wait if wait.nil?
          unless (wait.is_a?(Integer) || wait.is_a?(Float)) && wait.finite? && wait >= 0
            raise ArgumentError, "wait must be a finite non-negative number of seconds, got #{wait.inspect}"
          end

          [wait.to_f, @max_update_wait].min
        end

        # @api private
        # @since 0.1.0
        def poll_update_reply(run_id:, update_id:, wait:)
          deadline = @monotonic_clock.call + wait
          interval = UPDATE_POLL_MIN

          loop do
            rec = @store.find_update(update_id: update_id, run_id: run_id)
            return Failure(:not_found) unless rec
            return format_update_record(rec) unless rec.status == "accepted"

            remaining = deadline - @monotonic_clock.call
            return Failure[:pending, update_id] if remaining <= 0

            @sleeper.call([interval, remaining].min)
            interval = [interval * 2.0, UPDATE_POLL_MAX].min
          end
        end

        # @api private
        # @since 0.1.0
        def format_update_record(record)
          case record.status
          when "completed"
            Success(Values.deep_dup(record.reply))
          when "faulted"
            Failure[:faulted, Problem.from_h(record.reply) || Problem.runtime(detail: "Update faulted")]
          when "rejected"
            Failure[:rejected, Values.deep_dup(record.reply)]
          else
            Failure[:pending, record.update_id]
          end
        end

        # @api private
        # @since 0.1.0
        def validate_signal_with_start(type:, workflow_id:, input:, signal_name:, signal_data:)
          qualified_type = @registry.qualify_workflow_type(type.to_s)
          workflow_result = @registry.resolve_workflow(qualified_type)
          return workflow_result if workflow_result.failure?

          workflow = workflow_result.value!
          validated_input = workflow.class.validate_input(input)
          return validated_input if validated_input.failure?

          validated_signal = workflow.class.validate_signal_data(signal_name, signal_data)
          return validated_signal if validated_signal.failure?

          wf_id_result = @ids.validate_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          Success([workflow, qualified_type, wf_id_result.value!, validated_input.value!, validated_signal.value!])
        end

        # @api private
        # @since 0.1.0
        def validate_list_limit!(limit)
          return if limit.is_a?(Integer) && limit.between?(1, MAX_LIST_LIMIT)

          raise ArgumentError, "limit must be an Integer between 1 and #{MAX_LIST_LIMIT}, got #{limit.inspect}"
        end

        # @api private
        # @since 0.1.0
        def resolve_list_cursor(after)
          return Success(nil) if after.nil?

          @ids.validate_run_id(after)
        end

        # @api private
        # @since 0.1.0
        def resolve_workflow_id(workflow_id)
          return Success(@ids.generate_workflow_id(time: utc_now)) if workflow_id.nil?

          @ids.validate_workflow_id(workflow_id)
        end

        # @api private
        # @since 0.1.0
        def create_and_enqueue_run(
          workflow:,
          type:,
          workflow_id:,
          input:,
          id_conflict:,
          id_reuse:,
          queue:,
          execution_timeout:,
          memo: nil,
          search_attributes: nil,
          metadata: nil,
          parent_run_id: nil,
          parent_workflow_id: nil,
          parent_seq: nil,
          parent_close_policy: nil,
          child_depth: 0,
          enqueue_initial_task: true
        )
          now = utc_now
          new_run_id = @ids.generate_run_id(time: now)
          effective_queue = queue || workflow.class.config.queue || @default_queue
          effective_timeout = execution_timeout.nil? ? workflow.class.config.execution_timeout : execution_timeout
          deadline = compute_deadline(now, effective_timeout)

          @store.transaction do
            result = @store.create_run(
              workflow_id: workflow_id, run_id: new_run_id, type: type, queue: effective_queue,
              input: input, execution_deadline: deadline, started_at: now,
              id_conflict: id_conflict, id_reuse: id_reuse,
              memo: memo, search_attributes: search_attributes, metadata: metadata,
              parent_run_id: parent_run_id, parent_workflow_id: parent_workflow_id,
              parent_seq: parent_seq, parent_close_policy: parent_close_policy,
              child_depth: child_depth
            )
            return result if result.failure?

            run = result.value!
            return Success(run) if run.run_id != new_run_id

            schedule_new_run_jobs(
              run: run, workflow: workflow, queue: effective_queue,
              deadline: deadline, enqueue_initial_task: enqueue_initial_task
            )
            Success(run)
          end
        end

        # @api private
        # @since 0.1.0
        def schedule_new_run_jobs(run:, workflow:, queue:, deadline:, enqueue_initial_task:)
          if enqueue_initial_task
            @dispatcher.enqueue_workflow_task(
              workflow_id: run.workflow_id, run_id: run.run_id,
              queue: queue, priority: workflow.class.config.task_priority
            )
          end
          if deadline
            @dispatcher.enqueue_timer(
              workflow_id: run.workflow_id, run_id: run.run_id,
              seq: 0, at: deadline, execution_timeout: true
            )
          end
          @store.after_commit do
            @instrumenter.publish("workflow.started") { run_payload(run) }
          end
        end

        # @api private
        # @since 0.1.0
        def compute_deadline(now, timeout)
          return nil if timeout.nil?
          unless (timeout.is_a?(Integer) || timeout.is_a?(Float)) && timeout.finite? && timeout.positive?
            raise ArgumentError, "execution_timeout must be a finite positive number of seconds, got #{timeout.inspect}"
          end

          now + timeout.to_f
        end

        # @api private
        # @since 0.1.0
        def process_workflow_task(open_run, now)
          workflow = @registry.resolve_workflow(open_run.type).value!
          history = @store.load_events(open_run.run_id)
          outcome = replay_with_instrumentation(workflow: workflow, run: open_run, history: history)

          if exceeds_history_limit?(open_run, outcome.commands)
            return fault_history_too_large(open_run, now)
          end

          maybe_schedule_history_large_warning(open_run, outcome.commands)
          apply_task_commands(open_run: open_run, workflow: workflow, history: history, commands: outcome.commands,
            now: now)
        end

        # @api private
        # @since 0.1.0
        def replay_with_instrumentation(workflow:, run:, history:)
          metadata = history.first && history.first.type == Events::WORKFLOW_STARTED ? (history.first.data["metadata"] || {}) : {}
          int_ctx = InterceptorContext.new(
            phase: :workflow,
            operation: :task,
            workflow_id: run.workflow_id,
            run_id: run.run_id,
            workflow_type: run.type,
            metadata: metadata
          )
          InterceptorContext.run_chain(@workflow_interceptors, int_ctx) do |_ctx|
            @replayer.call(workflow: workflow, run: run, history: history, registry: @registry)
          end
        end

        # @api private
        # @since 0.1.0
        def publish_non_determinism(run, exception)
          Logging.warn(@logger, "Workflow non-determinism detected",
            workflow_id: run.workflow_id, run_id: run.run_id, type: run.type)
          @instrumenter.publish("non_determinism") do
            run_payload(run, detail: exception.message)
          end
        end

        # @api private
        # @since 0.1.0
        def exceeds_history_limit?(run, commands)
          run.history_length + commands.length > @history_max_events
        end

        # @api private
        # @since 0.1.0
        def maybe_schedule_history_large_warning(run, commands)
          projected = run.history_length + commands.length
          return unless projected > @history_warn_events
          return if @warned_history_mutex.synchronize { @warned_history_runs.key?(run.run_id) }

          @store.after_commit do
            should_publish = @warned_history_mutex.synchronize do
              next false if @warned_history_runs.key?(run.run_id)

              @warned_history_runs[run.run_id] = true
              true
            end
            next unless should_publish

            @instrumenter.publish("history.large") do
              run_payload(run, history_length: projected)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def apply_task_commands(open_run:, workflow:, history:, commands:, now:)
          terminal_command = nil
          task_work = {activities: [], timers: [], children: []}
          commands.each do |command|
            if terminal?(command)
              terminal_command = command
            else
              apply_non_terminal_command(open_run: open_run, command: command, now: now, task_work: task_work)
            end
          end

          if terminal_command
            apply_terminal_command(open_run: open_run, workflow: workflow, history: history, command: terminal_command,
              now: now)
          else
            update_open_run_status(open_run: open_run, workflow: workflow, now: now)
          end
          Success(:ok)
        end

        # @api private
        # @since 0.1.0
        def terminal?(command)
          command.is_a?(Commands::CompleteWorkflow) ||
            command.is_a?(Commands::FailWorkflow) ||
            command.is_a?(Commands::CancelWorkflow) ||
            command.is_a?(Commands::ContinueAsNew)
        end

        # @api private
        # @since 0.1.0
        def apply_non_terminal_command(open_run:, command:, now:, task_work:)
          return if apply_scheduling_command(open_run: open_run, command: command, now: now, task_work: task_work)

          apply_recording_or_composition_command(open_run: open_run, command: command, now: now)
        end

        # @api private
        # @since 0.1.0
        def apply_scheduling_command(open_run:, command:, now:, task_work:)
          case command
          when Commands::ScheduleActivity
            apply_schedule_activity(open_run: open_run, command: command, now: now, task_work: task_work)
          when Commands::CancelActivity
            apply_cancel_activity(open_run: open_run, command: command, now: now)
          when Commands::ScheduleTimer
            apply_schedule_timer(open_run: open_run, command: command, now: now, task_work: task_work)
          when Commands::CancelTimer
            apply_cancel_timer(open_run: open_run, command: command, now: now)
          when Commands::CancelScope
            apply_cancel_scope(open_run: open_run, command: command, now: now, task_work: task_work)
          when Commands::StartChildWorkflow
            apply_start_child_workflow(open_run: open_run, command: command, now: now, task_work: task_work)
          else
            return false
          end
          true
        end

        # @api private
        # @since 0.1.0
        def apply_recording_or_composition_command(open_run:, command:, now:)
          case command
          when Commands::ConsumeSignal
            apply_consume_signal(open_run: open_run, command: command, now: now)
          when Commands::RecordSideEffect
            apply_record_side_effect(open_run: open_run, command: command, now: now)
          when Commands::RecordMarker
            apply_record_marker(open_run: open_run, command: command, now: now)
          when Commands::RecordLocalActivity
            apply_record_local_activity(open_run: open_run, command: command, now: now)
          when Commands::RecordNotification
            apply_record_notification(open_run: open_run, command: command, now: now)
          when Commands::UpsertSearchAttributes
            apply_upsert_search_attributes(open_run: open_run, command: command, now: now)
          when Commands::CompleteUpdate
            apply_complete_update(open_run: open_run, command: command, now: now)
          when Commands::FailUpdate
            apply_fail_update(open_run: open_run, command: command, now: now)
          end
        end

        # @api private
        # @since 0.1.0
        def apply_consume_signal(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::SIGNAL_CONSUMED,
              data: {"signal_id" => command.signal_id, "name" => command.name, "signal_seq" => command.signal_seq},
              recorded_at: now
            }]
          )
        end

        # @api private
        # @since 0.1.0
        def apply_record_side_effect(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{type: Events::SIDE_EFFECT_RECORDED, data: {"value" => command.value}, recorded_at: now}]
          )
        end

        # @api private
        # @since 0.1.0
        def apply_record_marker(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{type: Events::MARKER_RECORDED, data: {"patch" => command.patch}, recorded_at: now}]
          )
        end

        # @api private
        # @since 0.1.0
        def apply_record_local_activity(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{type: Events::LOCAL_ACTIVITY_RECORDED, data: {"key" => command.key, "outcome" => command.outcome},
              recorded_at: now}]
          )
        end

        # @api private
        # @since 0.1.0
        def apply_schedule_activity(open_run:, command:, now:, task_work:)
          event = append_activity_scheduled_event(open_run, command, now)
          task_work[:activities] << [command.scope_id || "0", event.seq, command.shielded]
          record = @store.create_activity(
            run_id: open_run.run_id, seq: event.seq, key: command.key, queue: command.queue,
            retry_policy: command.retry_policy.to_h, timeouts: command.timeouts.to_h, scheduled_at: now
          )
          @dispatcher.enqueue_activity_task(
            workflow_id: open_run.workflow_id, run_id: open_run.run_id, seq: event.seq,
            attempt: 1, input: command.input, queue: command.queue
          )
          schedule_initial_activity_watchdog(open_run, record)
          notify_activity_scheduled(open_run, event.seq, command)
        end

        # @api private
        # @since 0.1.0
        def apply_cancel_activity(open_run:, command:, now:)
          seq = command.scheduled_seq
          record = @store.find_activity(run_id: open_run.run_id, seq: seq)
          if record && %w[scheduled running held].include?(record.status)
            cancelled = @store.cancel_activity_attempt(run_id: open_run.run_id, seq: seq, closed_at: now)
            notify_cancelled_activities(open_run, [seq]) if cancelled
          end
          @store.append_events(
            open_run.run_id,
            [{type: Events::ACTIVITY_CANCELLED, data: {"scheduled_seq" => seq}, recorded_at: now}]
          )
        end

        # @api private
        # @since 0.1.0
        def apply_cancel_scope(open_run:, command:, now:, task_work:)
          data = {"scope_id" => command.scope_id}
          data["reason"] = command.reason if command.reason
          @store.append_events(open_run.run_id, [{type: Events::SCOPE_CANCELLED, data: data, recorded_at: now}])

          timer_seqs, act_seqs, child_ids = collect_scope_cancel_targets(command, task_work)
          cancel_scope_timers(open_run, timer_seqs, command.reason, now)
          cancel_scope_activities(open_run, act_seqs, now)
          schedule_scope_child_cancellations(child_ids, command.reason)
        end

        # @api private
        # @since 0.1.0
        def collect_scope_cancel_targets(command, task_work)
          scope_id = command.scope_id
          timers = command.timer_seqs + task_work[:timers].filter_map { |sid, seq| seq if scope_covers?(scope_id, sid) }
          acts = command.activity_seqs + task_work[:activities].filter_map do |sid, seq, shielded|
            seq if !shielded && scope_covers?(scope_id, sid)
          end
          children = command.child_workflow_ids + task_work[:children].filter_map do |sid, cid|
            cid if scope_covers?(scope_id, sid)
          end
          [timers.uniq, acts.uniq, children.uniq]
        end

        # @api private
        # @since 0.1.0
        def scope_covers?(scope_id, target_scope_id)
          target_scope_id == scope_id || target_scope_id.start_with?("#{scope_id}.")
        end

        # @api private
        # @since 0.1.0
        def cancel_scope_timers(open_run, timer_seqs, reason, now)
          timer_seqs.each do |seq|
            next unless @store.cancel_timer(run_id: open_run.run_id, seq: seq)

            tdata = {"scheduled_seq" => seq}
            tdata["reason"] = reason if reason
            @store.append_events(open_run.run_id, [{type: Events::TIMER_CANCELLED, data: tdata, recorded_at: now}])
          end
        end

        # @api private
        # @since 0.1.0
        def cancel_scope_activities(open_run, activity_seqs, now)
          cancelled_acts = activity_seqs.select do |seq|
            @store.cancel_activity_attempt(run_id: open_run.run_id, seq: seq, closed_at: now)
          end
          notify_cancelled_activities(open_run, cancelled_acts) unless cancelled_acts.empty?
        end

        # @api private
        # @since 0.1.0
        def schedule_scope_child_cancellations(child_workflow_ids, reason)
          return if child_workflow_ids.empty?

          child_ids = child_workflow_ids.dup
          effective_reason = reason || "Scope cancelled"
          @store.after_commit do
            child_ids.each { |cid| cancel(workflow_id: cid, reason: effective_reason) }
          end
        end

        # @api private
        # @since 0.1.0
        def apply_record_notification(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::NOTIFICATION_RECORDED,
              data: {"name" => command.name, "payload" => command.payload},
              recorded_at: now
            }]
          )
          @store.after_commit do
            @instrumenter.publish("custom") do
              {
                name: command.name,
                payload: Values.deep_dup(command.payload),
                workflow_id: open_run.workflow_id,
                run_id: open_run.run_id
              }
            end
          end
        end

        # @api private
        # @since 0.1.0
        def apply_upsert_search_attributes(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{type: Events::SEARCH_ATTRIBUTES_UPSERTED, data: {"attributes" => command.attributes}, recorded_at: now}]
          )
          typed = command.attributes.transform_values do |entry|
            {"type" => entry["type"], "value" => SearchAttributes.deserialize_from_event(entry["type"], entry["value"])}
          end
          @store.upsert_search_attributes(run_id: open_run.run_id, attributes: typed)
        end

        # @api private
        # @since 0.1.0
        def apply_start_child_workflow(open_run:, command:, now:, task_work:)
          child_wf = resolve_child_workflow!(command.type)
          child_run_id = @ids.generate_run_id(time: now)
          deadline = compute_deadline(now, command.execution_timeout)
          event = append_child_started_event(open_run, command, child_run_id, now)
          create_res = create_child_run_record(
            open_run: open_run, command: command, child_wf: child_wf,
            child_run_id: child_run_id, event_seq: event.seq, deadline: deadline, now: now
          )
          if create_res.failure?
            record_child_start_failure(open_run, command, child_run_id, event.seq, create_res.failure, now)
            return
          end

          task_work[:children] << [command.scope_id || "0", command.workflow_id]
          child_run = create_res.value!
          schedule_new_run_jobs(
            run: child_run, workflow: child_wf, queue: child_run.queue,
            deadline: deadline, enqueue_initial_task: true
          )
        end

        # @api private
        # @since 0.1.0
        def resolve_child_workflow!(type)
          res = @registry.resolve_workflow(type)
          raise Error, "Unknown child workflow #{type.inspect}" if res.failure?

          res.value!
        end

        # @api private
        # @since 0.1.0
        def append_child_started_event(open_run, command, child_run_id, now)
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::CHILD_WORKFLOW_STARTED,
              data: {
                "type" => command.type,
                "child_workflow_id" => command.workflow_id,
                "child_run_id" => child_run_id,
                "parent_close_policy" => command.parent_close_policy,
                "scope_id" => command.scope_id
              },
              recorded_at: now
            }]
          ).first
        end

        # @api private
        # @since 0.1.0
        def create_child_run_record(open_run:, command:, child_wf:, child_run_id:, event_seq:, deadline:, now:)
          started_meta = load_started_metadata(open_run.run_id)
          @store.create_run(
            workflow_id: command.workflow_id,
            run_id: child_run_id,
            type: command.type,
            queue: command.queue || child_wf.class.config.queue || @default_queue,
            input: command.input,
            execution_deadline: deadline,
            started_at: now,
            id_conflict: :fail,
            id_reuse: :allow,
            parent_run_id: open_run.run_id,
            parent_workflow_id: open_run.workflow_id,
            parent_seq: event_seq,
            parent_close_policy: command.parent_close_policy,
            child_depth: open_run.child_depth + 1,
            metadata: started_meta.empty? ? nil : started_meta
          )
        end

        # @api private
        # @since 0.1.0
        def record_child_start_failure(open_run, command, child_run_id, event_seq, failure, now)
          problem = Problem.validation(
            detail: "Failed to start child workflow #{command.workflow_id}: #{failure.inspect}"
          )
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::CHILD_WORKFLOW_FAULTED,
              data: {
                "started_seq" => event_seq,
                "child_workflow_id" => command.workflow_id,
                "child_run_id" => child_run_id,
                "error" => problem.to_h
              },
              recorded_at: now
            }]
          )
          enqueue_task_for_run(open_run)
        end

        # @api private
        # @since 0.1.0
        def apply_complete_update(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::UPDATE_COMPLETED,
              data: {"update_id" => command.update_id, "reply" => command.reply},
              recorded_at: now
            }]
          )
          @store.complete_update(
            run_id: open_run.run_id,
            update_id: command.update_id,
            status: "completed",
            reply: command.reply,
            updated_at: now
          )
        end

        # @api private
        # @since 0.1.0
        def apply_fail_update(open_run:, command:, now:)
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::UPDATE_FAULTED,
              data: {"update_id" => command.update_id, "error" => command.problem.to_h},
              recorded_at: now
            }]
          )
          @store.complete_update(
            run_id: open_run.run_id,
            update_id: command.update_id,
            status: "faulted",
            reply: command.problem.to_h,
            updated_at: now
          )
        end

        # @api private
        # @since 0.1.0
        def append_activity_scheduled_event(open_run, command, now)
          data = {
            "key" => command.key, "input" => command.input, "queue" => command.queue,
            "retry_policy" => command.retry_policy.to_h, "timeouts" => command.timeouts.to_h
          }
          data["shielded"] = true if command.shielded
          data["scope_id"] = command.scope_id if command.scope_id && command.scope_id != "0"
          @store.append_events(
            open_run.run_id,
            [{type: Events::ACTIVITY_SCHEDULED, data: data, recorded_at: now}]
          ).first
        end

        # @api private
        # @since 0.1.0
        def notify_activity_scheduled(open_run, seq, command)
          @store.after_commit do
            @instrumenter.publish("activity.scheduled") do
              {
                workflow_id: open_run.workflow_id, run_id: open_run.run_id, seq: seq,
                activity: command.key, queue: command.queue, attempt: 1
              }
            end
          end
        end

        # @api private
        # @since 0.1.0
        def schedule_initial_activity_watchdog(open_run, record)
          timeouts = Timeouts.from_h(record.timeouts)
          return unless timeouts.any?

          deadline = @activity_runner.earliest_deadline(
            timeouts: timeouts,
            first_scheduled_at: record.first_scheduled_at,
            scheduled_at: record.scheduled_at
          )
          return unless deadline

          @dispatcher.enqueue_activity_watchdog(
            workflow_id: open_run.workflow_id,
            run_id: open_run.run_id,
            seq: record.seq,
            attempt: 1,
            at: deadline
          )
        end

        # @api private
        # @since 0.1.0
        def apply_schedule_timer(open_run:, command:, now:, task_work:)
          event = @store.append_events(
            open_run.run_id,
            [{type: Events::TIMER_SCHEDULED, data: build_schedule_timer_data(command), recorded_at: now}]
          ).first

          task_work[:timers] << [command.scope_id || "0", event.seq]
          @store.create_timer(run_id: open_run.run_id, seq: event.seq, fire_at: command.fire_at)
          @dispatcher.enqueue_timer(
            workflow_id: open_run.workflow_id,
            run_id: open_run.run_id,
            seq: event.seq,
            at: command.fire_at
          )
        end

        # @api private
        # @since 0.1.0
        def build_schedule_timer_data(command)
          data = {"duration" => command.duration, "fire_at" => command.fire_at.iso8601(6)}
          data["scope_id"] = command.scope_id if command.scope_id && command.scope_id != "0"
          data["local_attempt"] = command.local_attempt if command.local_attempt
          data
        end

        # @api private
        # @since 0.1.0
        def apply_cancel_timer(open_run:, command:, now:)
          return unless @store.cancel_timer(run_id: open_run.run_id, seq: command.scheduled_seq)

          data = {"scheduled_seq" => command.scheduled_seq}
          data["reason"] = command.reason if command.reason
          @store.append_events(
            open_run.run_id,
            [{type: Events::TIMER_CANCELLED, data: data, recorded_at: now}]
          )
        end

        # @api private
        # @since 0.1.0
        def apply_terminal_command(open_run:, workflow:, history:, command:, now:)
          case command
          when Commands::ContinueAsNew
            apply_continue_as_new(open_run: open_run, workflow: workflow, history: history, command: command, now: now)
          when Commands::CompleteWorkflow
            finalize_closed_run(
              open_run: open_run, now: now,
              event: {type: Events::WORKFLOW_COMPLETED, data: {"result" => command.result}, recorded_at: now},
              run_updates: {status: Status::COMPLETED, close_reason: "completed", result: command.result}
            )
          when Commands::FailWorkflow
            finalize_closed_run(
              open_run: open_run, now: now,
              event: {
                type: Events::WORKFLOW_FAULTED,
                data: {"error" => command.problem.to_h, "close_reason" => command.close_reason},
                recorded_at: now
              },
              run_updates: {status: Status::FAULTED, close_reason: command.close_reason, error: command.problem}
            )
          when Commands::CancelWorkflow
            finalize_closed_run(
              open_run: open_run, now: now,
              event: {type: Events::WORKFLOW_CANCELLED, data: {"reason" => command.reason}, recorded_at: now},
              run_updates: {status: Status::CANCELLED, close_reason: "cancelled"}
            )
          end
        end

        # @api private
        # @since 0.1.0
        def finalize_closed_run(open_run:, now:, event:, run_updates:)
          @store.append_events(open_run.run_id, [event])
          updated = @store.update_run(open_run.run_id, **run_updates, closed_at: now, updated_at: now)
          notify_parent_of_child_close(updated, now)
          schedule_parent_close_policies(updated)
          schedule_close_notifications(previous: open_run, updated: updated)
        end

        # @api private
        # @since 0.1.0
        def apply_continue_as_new(open_run:, workflow:, history:, command:, now:)
          limit_problem = check_continuation_limits(open_run)
          return fail_continue_as_new(open_run, workflow, history, limit_problem, now) if limit_problem

          unconsumed = extract_unconsumed_signals(@store.load_events(open_run.run_id))
          if unconsumed.length > @max_carried_signals
            problem = Problem.validation(detail: "Exceeded max_carried_signals limit (#{@max_carried_signals})")
            return fail_continue_as_new(open_run, workflow, history, problem, now)
          end

          new_run, deadline = persist_continued_run(open_run, workflow, command, unconsumed, now)
          schedule_new_run_jobs(
            run: new_run, workflow: workflow, queue: new_run.queue,
            deadline: deadline, enqueue_initial_task: true
          )
        end

        # @api private
        # @since 0.1.0
        def check_continuation_limits(open_run)
          return nil if open_run.continuation_count + 1 <= @max_continuations

          Problem.validation(detail: "Exceeded max_continuations limit (#{@max_continuations})")
        end

        # @api private
        # @since 0.1.0
        def fail_continue_as_new(open_run, workflow, history, problem, now)
          apply_terminal_command(
            open_run: open_run, workflow: workflow, history: history,
            command: Commands::FailWorkflow.new(problem: problem, close_reason: "faulted"), now: now
          )
        end

        # @api private
        # @since 0.1.0
        def persist_continued_run(open_run, workflow, command, unconsumed, now)
          new_run_id = @ids.generate_run_id(time: now)
          deadline = compute_deadline(now, workflow.class.config.execution_timeout)
          started_meta = load_started_metadata(open_run.run_id)
          carried_events = unconsumed.map do |evt|
            {type: Events::SIGNAL_RECEIVED, data: Values.deep_dup(evt.data), recorded_at: evt.recorded_at}
          end
          close_event = {
            type: Events::WORKFLOW_CONTINUED_AS_NEW,
            data: {"new_run_id" => new_run_id, "input" => command.input},
            recorded_at: now
          }

          new_run = @store.continue_run_as_new(
            **continued_run_attrs(open_run, new_run_id, command, deadline, now),
            metadata: started_meta.empty? ? nil : started_meta,
            carried_events: carried_events,
            close_event: close_event
          )
          [new_run, deadline]
        end

        # @api private
        # @since 0.1.0
        def continued_run_attrs(open_run, new_run_id, command, deadline, now)
          {
            old_run_id: open_run.run_id, workflow_id: open_run.workflow_id, new_run_id: new_run_id,
            type: open_run.type, queue: open_run.queue, input: command.input, started_at: now,
            execution_deadline: deadline, memo: open_run.memo, parent_run_id: open_run.parent_run_id,
            parent_workflow_id: open_run.parent_workflow_id, parent_seq: open_run.parent_seq,
            parent_close_policy: open_run.parent_close_policy, child_depth: open_run.child_depth,
            continuation_count: open_run.continuation_count + 1
          }
        end

        # @api private
        # @since 0.1.0
        def prepare_update_request(workflow_id:, name:, data:, update_id:)
          wf_id_res = @ids.validate_workflow_id(workflow_id)
          return wf_id_res if wf_id_res.failure?

          upd_id_res = resolve_update_id(update_id)
          return upd_id_res if upd_id_res.failure?

          wf_id = wf_id_res.value!
          open_run = @store.find_open_run(wf_id)
          return closed_or_not_found(wf_id) unless open_run

          resolve_update_workflow_and_data(wf_id, upd_id_res.value!, open_run, name, data)
        end

        # @api private
        # @since 0.1.0
        def resolve_update_workflow_and_data(wf_id, resolved_upd_id, open_run, name, data)
          workflow_result = @registry.resolve_workflow(open_run.type)
          return workflow_result if workflow_result.failure?

          workflow = workflow_result.value!
          validated = workflow.class.validate_update_data(name, data)
          return validated if validated.failure?

          norm_data = validated.value!
          digest = Digest::SHA256.hexdigest(Values.canonical_dump([name.to_s, norm_data]))
          Success(
            workflow_id: wf_id, update_id: resolved_upd_id, open_run: open_run,
            workflow: workflow, norm_data: norm_data, request_digest: digest
          )
        end

        # @api private
        # @since 0.1.0
        def resolve_existing_update(existing, update_id, request_digest, effective_wait)
          return Failure[:update_id_conflict, update_id] unless existing.request_digest == request_digest
          return format_update_record(existing) unless existing.status == "accepted"

          poll_update_reply(run_id: existing.run_id, update_id: update_id, wait: effective_wait)
        end

        # @api private
        # @since 0.1.0
        def validate_update_in_replay(workflow, open_run, name, norm_data)
          history = @store.load_events(open_run.run_id)
          @replayer.validate_update(
            workflow: workflow, run: open_run, history: history, update_name: name, data: norm_data
          )
        end

        # @api private
        # @since 0.1.0
        def accept_and_await_update(ctx, name, effective_wait)
          accepted_run_id = nil
          record = nil
          accept_res = @store.transaction do
            @store.with_open_run_lock(ctx[:workflow_id]) do |locked_run|
              res = persist_accepted_update(locked_run, ctx, name)
              if res.success?
                accepted_run_id = locked_run.run_id
                record = res.value!
              end
              res
            end
          end
          return accept_res if accept_res.failure?
          return format_update_record(record) unless record.status == "accepted"

          poll_update_reply(run_id: accepted_run_id, update_id: ctx[:update_id], wait: effective_wait)
        end

        # @api private
        # @since 0.1.0
        def persist_accepted_update(locked_run, ctx, name)
          return closed_or_not_found(ctx[:workflow_id]) unless locked_run
          return Failure(:closed) unless locked_run.run_id == ctx[:open_run].run_id

          outcome, rec = @store.create_or_find_update(
            run_id: locked_run.run_id, update_id: ctx[:update_id], name: name.to_s,
            request_digest: ctx[:request_digest], data: ctx[:norm_data], created_at: utc_now
          )
          return Failure[:update_id_conflict, ctx[:update_id]] if outcome == :conflict

          if outcome == :created
            append_update_accepted_event(locked_run, ctx, name)
            enqueue_task_for_run(locked_run) unless @store.suspended?(workflow_id: ctx[:workflow_id])
          end
          Success(rec)
        end

        # @api private
        # @since 0.1.0
        def append_update_accepted_event(locked_run, ctx, name)
          @store.append_events(
            locked_run.run_id,
            [{
              type: Events::UPDATE_ACCEPTED,
              data: {"update_id" => ctx[:update_id], "name" => name.to_s, "data" => ctx[:norm_data]},
              recorded_at: utc_now
            }]
          )
        end

        # @api private
        # @since 0.1.0
        def extract_unconsumed_signals(events)
          consumed_ids = {}
          events.each do |evt|
            consumed_ids[evt.data["signal_id"]] = true if evt.type == Events::SIGNAL_CONSUMED
          end
          events.select { |evt| evt.type == Events::SIGNAL_RECEIVED && !consumed_ids.key?(evt.data["signal_id"]) }
        end

        # Notifies a parent workflow when its child closes, locking the parent's open-run row
        # AFTER the child's (child-then-parent lock ordering to prevent deadlocks).
        #
        # @api private
        # @since 0.1.0
        def notify_parent_of_child_close(child_run, now)
          return unless child_run.parent_run_id && child_run.parent_workflow_id && child_run.parent_seq

          @store.with_open_run_lock(child_run.parent_workflow_id) do |parent_open|
            next unless parent_open && parent_open.run_id == child_run.parent_run_id && parent_open.open?

            event = build_child_close_event(child_run, now)
            @store.append_events(parent_open.run_id, [event])
            enqueue_task_for_run(parent_open) unless @store.suspended?(workflow_id: parent_open.workflow_id)
          end
        end

        # @api private
        # @since 0.1.0
        def build_child_close_event(child_run, now)
          base = {
            "started_seq" => child_run.parent_seq,
            "child_workflow_id" => child_run.workflow_id,
            "child_run_id" => child_run.run_id
          }
          case child_run.status
          when Status::COMPLETED
            {type: Events::CHILD_WORKFLOW_COMPLETED, data: base.merge("result" => child_run.result), recorded_at: now}
          when Status::FAULTED
            err = child_run.error ? child_run.error.to_h : Problem.runtime(detail: "Child workflow faulted").to_h
            {type: Events::CHILD_WORKFLOW_FAULTED, data: base.merge("error" => err), recorded_at: now}
          else
            {type: Events::CHILD_WORKFLOW_CANCELLED, data: base.merge("reason" => child_run.close_reason), recorded_at: now}
          end
        end

        # Applies parent-close policies to open children AFTER the parent commits and releases its
        # open-run lock, avoiding AB-BA deadlocks with child-then-parent close notifications.
        #
        # @api private
        # @since 0.1.0
        def schedule_parent_close_policies(parent_run)
          parent_run_id = parent_run.run_id
          @store.after_commit do
            children = @store.find_open_children(parent_run_id: parent_run_id)
            children.each do |child|
              case child.parent_close_policy
              when "abandon"
                next
              when "request_cancel"
                cancel(workflow_id: child.workflow_id, reason: "Parent workflow closed")
              else
                terminate(workflow_id: child.workflow_id, reason: "Parent workflow closed")
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def re_enqueue_released_activities(open_run, released)
          return if released.empty?

          events = @store.load_events(open_run.run_id)
          input_by_seq = {}
          events.each do |evt|
            input_by_seq[evt.seq] = evt.data["input"] || {} if evt.type == Events::ACTIVITY_SCHEDULED
          end

          released.each do |record|
            @dispatcher.enqueue_activity_task(
              workflow_id: open_run.workflow_id,
              run_id: open_run.run_id,
              seq: record.seq,
              attempt: record.attempt,
              input: input_by_seq[record.seq] || {},
              queue: record.queue
            )
            schedule_initial_activity_watchdog(open_run, record)
          end
        end

        # @api private
        # @since 0.1.0
        def update_open_run_status(open_run:, workflow:, now:)
          next_status = @store.open_activities?(open_run.run_id) ? Status::RUNNING : Status::WAITING
          return if open_run.status == next_status

          updated = @store.update_run(open_run.run_id, status: next_status, updated_at: now)
          @store.after_commit do
            @instrumenter.publish("workflow.status_changed") do
              run_payload(updated, from: open_run.status, to: updated.status)
            end
          end
          workflow
        end

        # @api private
        # @since 0.1.0
        def fault_execution_timeout(open_run, now)
          problem = Problem.timeout(detail: "Workflow execution timeout exceeded")
          apply_terminal_command(
            open_run: open_run,
            workflow: nil,
            history: [],
            command: Commands::FailWorkflow.new(problem: problem, close_reason: "timed_out"),
            now: now
          )
          Success(:timed_out)
        end

        # @api private
        # @since 0.1.0
        def fault_history_too_large(open_run, now)
          problem = Problem.history_too_large(detail: "Workflow history exceeded #{@history_max_events} events")
          apply_terminal_command(
            open_run: open_run,
            workflow: nil,
            history: [],
            command: Commands::FailWorkflow.new(problem: problem, close_reason: "faulted"),
            now: now
          )
          Success(:history_too_large)
        end

        # @api private
        # @since 0.1.0
        def fire_execution_timeout_timer(open_run, now)
          deadline = open_run.execution_deadline
          return Success(:noop) unless deadline

          if now < deadline
            @dispatcher.enqueue_timer(
              workflow_id: open_run.workflow_id,
              run_id: open_run.run_id,
              seq: 0,
              at: deadline,
              execution_timeout: true
            )
            return Success(:rescheduled)
          end

          fault_execution_timeout(open_run, now)
        end

        # @api private
        # @since 0.1.0
        def fire_durable_timer(open_run, seq, now)
          timer = @store.find_timer(run_id: open_run.run_id, seq: seq)
          return Success(:noop) unless timer && timer.status == "scheduled"

          if now < timer.fire_at
            @dispatcher.enqueue_timer(
              workflow_id: open_run.workflow_id,
              run_id: open_run.run_id,
              seq: seq,
              at: timer.fire_at
            )
            return Success(:rescheduled)
          end

          return Success(:noop) unless @store.fire_timer(run_id: open_run.run_id, seq: seq)

          @store.append_events(
            open_run.run_id,
            [{type: Events::TIMER_FIRED, data: {"scheduled_seq" => seq}, recorded_at: now}]
          )
          enqueue_task_for_run(open_run) unless @store.suspended?(workflow_id: open_run.workflow_id)
          @store.after_commit do
            @instrumenter.publish("timer.fired") do
              {workflow_id: open_run.workflow_id, run_id: open_run.run_id, seq: seq}
            end
          end
          Success(:fired)
        end

        # @api private
        # @since 0.1.0
        def append_validated_signal(open_run:, name:, data:)
          workflow_result = @registry.resolve_workflow(open_run.type)
          return workflow_result if workflow_result.failure?

          validated = workflow_result.value!.class.validate_signal_data(name, data)
          return validated if validated.failure?

          sig_id = record_signal_event(open_run: open_run, name: name, normalized_data: validated.value!)
          Success(sig_id)
        end

        # @api private
        # @since 0.1.0
        def record_signal_event(open_run:, name:, normalized_data:)
          now = utc_now
          sig_id = @ids.generate_signal_id(time: now)
          @store.append_events(
            open_run.run_id,
            [{
              type: Events::SIGNAL_RECEIVED,
              data: {"signal_id" => sig_id, "name" => name.to_s, "data" => normalized_data},
              recorded_at: now
            }]
          )
          enqueue_task_for_run(open_run) unless @store.suspended?(workflow_id: open_run.workflow_id)
          @store.after_commit do
            @instrumenter.publish("signal.received") do
              {workflow_id: open_run.workflow_id, run_id: open_run.run_id, signal: name.to_s, signal_id: sig_id}
            end
          end
          sig_id
        end

        # @api private
        # @since 0.1.0
        def enqueue_task_for_run(open_run)
          workflow_result = @registry.resolve_workflow(open_run.type)
          priority = workflow_result.success? ? workflow_result.value!.class.config.task_priority : nil
          @dispatcher.enqueue_workflow_task(
            workflow_id: open_run.workflow_id,
            run_id: open_run.run_id,
            queue: open_run.queue,
            priority: priority
          )
        end

        # @api private
        # @since 0.1.0
        def cancel_unshielded_activities(open_run:, events:, now:)
          cancelled = []
          events.each do |evt|
            next unless evt.type == Events::ACTIVITY_SCHEDULED
            next if evt.data["shielded"] == true

            cancelled << evt.seq if @store.cancel_activity_attempt(run_id: open_run.run_id, seq: evt.seq,
              closed_at: now)
          end
          notify_cancelled_activities(open_run, cancelled) unless cancelled.empty?
        end

        # @api private
        # @since 0.1.0
        def load_started_metadata(run_id)
          first = @store.load_events(run_id).first
          first && first.type == Events::WORKFLOW_STARTED ? (first.data["metadata"] || {}) : {}
        end

        # @api private
        # @since 0.1.0
        def closed_or_not_found(workflow_id)
          @store.find_latest_run(workflow_id) ? Failure(:closed) : Failure(:not_found)
        end

        # @api private
        # @since 0.1.0
        def notify_cancelled_activities(open_run, seqs)
          @store.after_commit do
            seqs.each do |seq|
              @instrumenter.publish("activity.cancelled") do
                {workflow_id: open_run.workflow_id, run_id: open_run.run_id, seq: seq}
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def schedule_close_notifications(previous:, updated:)
          event_name =
            case updated.status
            when Status::COMPLETED then "workflow.completed"
            when Status::FAULTED then "workflow.faulted"
            when Status::CANCELLED then "workflow.cancelled"
            end

          @store.after_commit do
            if previous.status != updated.status
              @instrumenter.publish("workflow.status_changed") do
                run_payload(updated, from: previous.status, to: updated.status)
              end
            end
            if event_name
              @instrumenter.publish(event_name) do
                extra = {close_reason: updated.close_reason}
                extra[:error_type] = updated.error.type if updated.error
                run_payload(updated, **extra)
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def run_payload(run, **extra)
          {
            workflow_id: run.workflow_id,
            run_id: run.run_id,
            type: run.type,
            queue: run.queue,
            status: run.status
          }.merge(extra)
        end

        # @api private
        # @since 0.1.0
        def utc_now
          @clock.call.getutc
        end
      end
    end
  end
end
