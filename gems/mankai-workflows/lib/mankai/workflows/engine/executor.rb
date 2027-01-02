# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    module Engine
      # Orchestrates durable workflow lifecycle transitions, task execution, timers, signals,
      # queries, cancellation, termination, and activity execution.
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

        # Maximum allowed page size for {#list}.
        #
        # @api public
        # @since 0.1.0
        MAX_LIST_LIMIT = 500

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

        # @param store [Store]
        # @param registry [Registry]
        # @param dispatcher [Dispatcher]
        # @param ids [IDs]
        # @param instrumenter [Instrumenter]
        # @param logger [Object, nil]
        # @param clock [#call]
        # @param guard_calls [Boolean]
        # @param default_queue [String]
        # @param task_priority [Integer]
        # @param history_warn_events [Integer]
        # @param history_max_events [Integer]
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
          guard_calls: false,
          default_queue: DEFAULT_QUEUE,
          task_priority: DEFAULT_TASK_PRIORITY,
          history_warn_events: DEFAULT_HISTORY_WARN_EVENTS,
          history_max_events: DEFAULT_HISTORY_MAX_EVENTS,
          random: Random.new
        )
          @store = store
          @registry = registry
          @dispatcher = dispatcher
          @ids = ids
          @instrumenter = instrumenter
          @logger = logger
          @clock = clock
          @default_queue = default_queue
          @task_priority = task_priority
          @history_warn_events = history_warn_events
          @history_max_events = history_max_events
          @warned_history_mutex = Mutex.new
          @warned_history_runs = {}
          @replayer = Replayer.new(ids: ids, guard_calls: guard_calls, logger: logger)
          @activity_runner = ActivityRunner.new(
            store: store,
            registry: registry,
            dispatcher: dispatcher,
            instrumenter: instrumenter,
            logger: logger,
            clock: clock,
            random: random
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
          execution_timeout: nil
        )
          qualified_type = @registry.qualify_workflow_type(type.to_s)
          workflow_result = @registry.resolve_workflow(qualified_type)
          return workflow_result if workflow_result.failure?

          workflow = workflow_result.value!
          validated_input = workflow.class.validate_input(input)
          return validated_input if validated_input.failure?

          wf_id_result = resolve_workflow_id(workflow_id)
          return wf_id_result if wf_id_result.failure?

          create_and_enqueue_run(
            workflow: workflow,
            type: qualified_type,
            workflow_id: wf_id_result.value!,
            input: validated_input.value!,
            id_conflict: id_conflict,
            id_reuse: id_reuse,
            queue: queue,
            execution_timeout: execution_timeout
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
        def retry_run(workflow_id:, input: Client::UNSET)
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
            id_reuse: :allow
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
          execution_timeout: nil
        )
          validated = validate_signal_with_start(
            type: type, workflow_id: workflow_id, input: input,
            signal_name: signal_name, signal_data: signal_data
          )
          return validated if validated.failure?

          workflow, qualified_type, wf_id, norm_input, norm_sig = validated.value!
          @store.transaction do
            run_result = create_and_enqueue_run(
              workflow: workflow, type: qualified_type, workflow_id: wf_id, input: norm_input,
              id_conflict: :use_existing, id_reuse: :allow, queue: queue,
              execution_timeout: execution_timeout, enqueue_initial_task: false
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
              cancel_unshielded_scheduled_activities(open_run: open_run, events: events, now: now)
              enqueue_task_for_run(open_run)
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

        # Lists runs newest first with bounded `limit` and run-id cursor `after`.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def list(type: nil, status: nil, limit: 50, after: nil)
          validate_list_limit!(limit)
          return Failure(:invalid_status) if status && !Status.valid?(status.to_s)

          cursor = resolve_list_cursor(after)
          return cursor if cursor.failure?

          qualified_type = type ? @registry.qualify_workflow_type(type.to_s) : nil
          Success(@store.list_runs(type: qualified_type, status: status&.to_s, limit: limit, after: cursor.value!))
        end

        # Executes one workflow task atomically: lock -> load -> replay -> append -> enqueue ->
        # update status -> after-commit notifications.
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
              id_conflict: id_conflict, id_reuse: id_reuse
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
          apply_task_commands(open_run: open_run, workflow: workflow, commands: outcome.commands, now: now)
        end

        # @api private
        # @since 0.1.0
        def replay_with_instrumentation(workflow:, run:, history:)
          @replayer.call(workflow: workflow, run: run, history: history, registry: @registry)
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
        def apply_task_commands(open_run:, workflow:, commands:, now:)
          terminal_command = nil
          commands.each do |command|
            if terminal?(command)
              terminal_command = command
            else
              apply_non_terminal_command(open_run: open_run, command: command, now: now)
            end
          end

          if terminal_command
            apply_terminal_command(open_run: open_run, command: terminal_command, now: now)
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
            command.is_a?(Commands::CancelWorkflow)
        end

        # @api private
        # @since 0.1.0
        def apply_non_terminal_command(open_run:, command:, now:)
          case command
          when Commands::ScheduleActivity
            apply_schedule_activity(open_run: open_run, command: command, now: now)
          when Commands::CancelActivity
            apply_cancel_activity(open_run: open_run, command: command, now: now)
          when Commands::ScheduleTimer
            apply_schedule_timer(open_run: open_run, command: command, now: now)
          when Commands::CancelTimer
            apply_cancel_timer(open_run: open_run, command: command, now: now)
          when Commands::ConsumeSignal
            @store.append_events(
              open_run.run_id,
              [{
                type: Events::SIGNAL_CONSUMED,
                data: {"signal_id" => command.signal_id, "name" => command.name, "signal_seq" => command.signal_seq},
                recorded_at: now
              }]
            )
          when Commands::RecordSideEffect
            @store.append_events(
              open_run.run_id,
              [{type: Events::SIDE_EFFECT_RECORDED, data: {"value" => command.value}, recorded_at: now}]
            )
          end
        end

        # @api private
        # @since 0.1.0
        def apply_schedule_activity(open_run:, command:, now:)
          event = append_activity_scheduled_event(open_run, command, now)
          record = @store.create_activity(
            run_id: open_run.run_id, seq: event.seq, key: command.key, queue: command.queue,
            retry_policy: command.retry_policy, timeouts: command.timeouts, scheduled_at: now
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
          if record && (record.status == "scheduled" || record.status == "running")
            cancelled = @store.fail_activity_attempt(
              run_id: open_run.run_id,
              seq: seq,
              attempt: record.attempt,
              status: "cancelled",
              closed_at: now,
              last_error: nil
            )
            notify_cancelled_activities(open_run, [seq]) if cancelled
          end
          @store.append_events(
            open_run.run_id,
            [{type: Events::ACTIVITY_CANCELLED, data: {"scheduled_seq" => seq}, recorded_at: now}]
          )
        end

        # @api private
        # @since 0.1.0
        def append_activity_scheduled_event(open_run, command, now)
          data = {
            "key" => command.key, "input" => command.input, "queue" => command.queue,
            "retry_policy" => command.retry_policy, "timeouts" => command.timeouts
          }
          data["shielded"] = true if command.shielded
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
        def apply_schedule_timer(open_run:, command:, now:)
          event = @store.append_events(
            open_run.run_id,
            [{
              type: Events::TIMER_SCHEDULED,
              data: {"duration" => command.duration, "fire_at" => command.fire_at.iso8601(6)},
              recorded_at: now
            }]
          ).first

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
        def apply_terminal_command(open_run:, command:, now:)
          case command
          when Commands::CompleteWorkflow
            @store.append_events(
              open_run.run_id,
              [{type: Events::WORKFLOW_COMPLETED, data: {"result" => command.result}, recorded_at: now}]
            )
            updated = @store.update_run(
              open_run.run_id,
              status: Status::COMPLETED,
              close_reason: "completed",
              result: command.result,
              closed_at: now,
              updated_at: now
            )
            schedule_close_notifications(previous: open_run, updated: updated)
          when Commands::FailWorkflow
            @store.append_events(
              open_run.run_id,
              [{
                type: Events::WORKFLOW_FAULTED,
                data: {"error" => command.problem.to_h, "close_reason" => command.close_reason},
                recorded_at: now
              }]
            )
            updated = @store.update_run(
              open_run.run_id,
              status: Status::FAULTED,
              close_reason: command.close_reason,
              error: command.problem,
              closed_at: now,
              updated_at: now
            )
            schedule_close_notifications(previous: open_run, updated: updated)
          when Commands::CancelWorkflow
            @store.append_events(
              open_run.run_id,
              [{type: Events::WORKFLOW_CANCELLED, data: {"reason" => command.reason}, recorded_at: now}]
            )
            updated = @store.update_run(
              open_run.run_id,
              status: Status::CANCELLED,
              close_reason: "cancelled",
              closed_at: now,
              updated_at: now
            )
            schedule_close_notifications(previous: open_run, updated: updated)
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
          enqueue_task_for_run(open_run)
          @store.after_commit do
            @instrumenter.publish("timer.fired") do
              run_payload(open_run, seq: seq, fired_at: now)
            end
          end
          Success(:fired)
        end

        # @api private
        # @since 0.1.0
        def append_validated_signal(open_run:, name:, data:)
          workflow = @registry.resolve_workflow(open_run.type).value!
          validated = workflow.class.validate_signal_data(name, data)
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
              data: {"signal_id" => sig_id, "name" => name.to_s, "payload" => normalized_data},
              recorded_at: now
            }]
          )
          enqueue_task_for_run(open_run)
          @store.after_commit do
            @instrumenter.publish("signal.received") do
              run_payload(open_run, signal_id: sig_id, name: name.to_s)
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
        def cancel_unshielded_scheduled_activities(open_run:, events:, now:)
          scheduled_seqs, shielded = collect_scheduled_activity_seqs(events)
          if shielded.empty?
            cancelled = @store.cancel_pending_activities(run_id: open_run.run_id, closed_at: now)
            return notify_cancelled_activities(open_run, cancelled)
          end

          cancelled = scheduled_seqs.select do |seq|
            !shielded[seq] && cancel_if_scheduled(open_run.run_id, seq, now)
          end
          notify_cancelled_activities(open_run, cancelled)
        end

        # @api private
        # @since 0.1.0
        def collect_scheduled_activity_seqs(events)
          scheduled_seqs = []
          shielded = {}
          events.each do |evt|
            next unless evt.type == Events::ACTIVITY_SCHEDULED

            scheduled_seqs << evt.seq
            shielded[evt.seq] = true if evt.data["shielded"]
          end
          [scheduled_seqs, shielded]
        end

        # @api private
        # @since 0.1.0
        def cancel_if_scheduled(run_id, seq, now)
          rec = @store.find_activity(run_id: run_id, seq: seq)
          return false unless rec && rec.status == "scheduled"

          @store.fail_activity_attempt(
            run_id: run_id, seq: seq, attempt: rec.attempt,
            status: "cancelled", closed_at: now, last_error: nil
          )
        end

        # @api private
        # @since 0.1.0
        def closed_or_not_found(workflow_id)
          @store.find_latest_run(workflow_id) ? Failure(:closed) : Failure(:not_found)
        end

        # @api private
        # @since 0.1.0
        def notify_cancelled_activities(open_run, seqs)
          return if seqs.empty?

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
          terminal_event =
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
            if terminal_event
              @instrumenter.publish(terminal_event) { close_payload(updated) }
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
            status: run.status
          }.merge(extra)
        end

        # @api private
        # @since 0.1.0
        def close_payload(run)
          payload = run_payload(run, close_reason: run.close_reason, closed_at: run.closed_at)
          payload[:error_type] = run.error.type if run.error
          payload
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
