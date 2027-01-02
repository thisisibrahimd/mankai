# frozen_string_literal: true

require "digest"
require "dry/monads"

module Mankai
  module Workflows
    module Engine
      # Fiber-local execution context and deterministic multi-Fiber cooperative scheduler mediating
      # every workflow API call.
      #
      # Stored exclusively in `Fiber[:mankai_workflow_context]` (never on `Workflow` ivars) so
      # Hanami 3 memoized workflow components stay isolated across concurrent worker threads.
      #
      # @api private
      # @since 0.1.0
      class Context
        include Dry::Monads[:result]
        extend Dry::Monads[:result]

        # Fiber-local storage key for the active execution context.
        #
        # @api private
        # @since 0.1.0
        FIBER_KEY = :mankai_workflow_context

        # Default cap on concurrent `async` futures per workflow task.
        #
        # @api private
        # @since 0.1.0
        DEFAULT_MAX_CONCURRENT_FUTURES = 100

        # Default cap on nested child workflow depth.
        #
        # @api private
        # @since 0.1.0
        DEFAULT_MAX_CHILD_DEPTH = 16

        # Default history length threshold at which `info.continue_as_new_suggested` becomes true.
        #
        # @api private
        # @since 0.1.0
        DEFAULT_CONTINUE_AS_NEW_THRESHOLD = 5_000

        # Default cooperative timeout budget (seconds) for local activities.
        #
        # @api private
        # @since 0.1.0
        DEFAULT_LOCAL_ACTIVITY_TIMEOUT = 10.0

        # Allowed parent-close policies for child workflows.
        #
        # @api private
        # @since 0.1.0
        PARENT_CLOSE_POLICIES = %w[terminate request_cancel abandon].freeze

        # Internal unwind exception carrying an explicit `fail_workflow` or validation/config fault.
        #
        # @api private
        # @since 0.1.0
        class FaultSignal < Error
          # @api private
          # @since 0.1.0
          attr_reader :problem

          # @api private
          # @since 0.1.0
          attr_reader :close_reason

          # @api private
          # @since 0.1.0
          def initialize(problem, close_reason: "faulted")
            @problem = problem
            @close_reason = close_reason
            super(problem.detail || problem.title || problem.type)
          end
        end

        # Internal unwind exception triggered by `Workflow#continue_as_new`.
        #
        # @api private
        # @since 0.1.0
        class ContinueAsNewSignal < Error
          # @api private
          # @since 0.1.0
          attr_reader :input

          # @api private
          # @since 0.1.0
          def initialize(input)
            @input = input
            super("continue_as_new")
          end
        end

        # Mutable cooperative Fiber scheduling record owned exclusively by a single-threaded task replay.
        #
        # @api private
        # @since 0.1.0
        class FiberTask
          # @api private
          # @since 0.1.0
          attr_accessor :id, :fiber, :scope, :shielded_depth, :future, :state, :wake_seq,
            :wake_predicate, :wake_payload, :kind

          # @api private
          # @since 0.1.0
          def initialize(
            id:, fiber:, scope:, shielded_depth: 0, future: nil, state: :ready,
            wake_seq: nil, wake_predicate: nil, wake_payload: nil, kind: :future
          )
            @id = id
            @fiber = fiber
            @scope = scope
            @shielded_depth = shielded_depth
            @future = future
            @state = state
            @wake_seq = wake_seq
            @wake_predicate = wake_predicate
            @wake_payload = wake_payload
            @kind = kind
          end
        end

        # Sentinel indicating a local activity replay consumed a retry timer and should loop.
        #
        # @api private
        # @since 0.1.0
        LOCAL_RETRY_NEXT = Object.new.freeze

        # @return [String]
        #
        # @api private
        # @since 0.1.0
        attr_reader :workflow_id

        # @return [String]
        #
        # @api private
        # @since 0.1.0
        attr_reader :run_id

        # @return [String]
        #
        # @api private
        # @since 0.1.0
        attr_reader :workflow_type

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        attr_reader :replaying

        # @return [Array<Object>]
        #
        # @api private
        # @since 0.1.0
        def new_commands
          @new_commands.dup.freeze
        end

        # @param command [Object]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def append_command(command)
          @new_commands << command
        end

        class << self
          # Returns the active {Context} for the current Fiber, or raises {IllegalCallError}.
          #
          # @return [Context]
          # @raise [Mankai::Workflows::IllegalCallError]
          #
          # @api private
          # @since 0.1.0
          def current!
            ctx = Fiber[FIBER_KEY]
            return ctx if ctx

            raise IllegalCallError, "Workflow helpers may only be called while a workflow is executing"
          end

          # Binds `context` to the current Fiber for the duration of the block.
          #
          # @param context [Context]
          # @return [Object]
          #
          # @api private
          # @since 0.1.0
          def with_current(context)
            previous = Fiber[FIBER_KEY]
            Fiber[FIBER_KEY] = context
            yield
          ensure
            Fiber[FIBER_KEY] = previous
          end

          # Serializes an activity business `Failure` value preserving Symbol tags across JSON.
          #
          # @param value [Object]
          # @return [Dry::Monads::Result] Success(encoded_hash) or Failure(Problem)
          #
          # @api private
          # @since 0.1.0
          def encode_failure(value)
            if value.is_a?(Symbol)
              Success({"kind" => "symbol", "value" => value.name})
            elsif value.is_a?(Array) && !value.empty? && value.first.is_a?(Symbol)
              Values.validate_and_normalize(value[1..], label: "failure").fmap do |rest|
                {"kind" => "tagged", "tag" => value.first.name, "rest" => rest}
              end
            else
              Values.validate_and_normalize(value, label: "failure").fmap do |normalized|
                {"kind" => "value", "value" => normalized}
              end
            end
          end

          # Restores an activity business `Failure` value from its encoded JSON representation.
          #
          # @param encoded [Hash]
          # @return [Object]
          #
          # @api private
          # @since 0.1.0
          def decode_failure(encoded)
            case encoded["kind"]
            when "symbol"
              encoded["value"].to_sym
            when "tagged"
              [encoded["tag"].to_sym, *Values.deep_dup(encoded["rest"])]
            else
              Values.deep_dup(encoded["value"])
            end
          end
        end

        # @param run [RunDescription]
        # @param history [Array<HistoryEvent>]
        # @param registry [Registry, nil]
        # @param ids [IDs]
        # @param call_guard [CallGuard, nil]
        # @param read_only [Boolean]
        # @param workflow_instance [Workflow, nil]
        # @param max_concurrent_futures [Integer]
        # @param max_child_depth [Integer]
        # @param continue_as_new_threshold [Integer]
        # @param search_declarations [Hash{String => Symbol}]
        # @param clock [#call]
        #
        # @api private
        # @since 0.1.0
        def initialize(
          run:,
          history:,
          registry: nil,
          ids: IDs.new,
          call_guard: nil,
          read_only: false,
          workflow_instance: nil,
          max_concurrent_futures: DEFAULT_MAX_CONCURRENT_FUTURES,
          max_child_depth: DEFAULT_MAX_CHILD_DEPTH,
          continue_as_new_threshold: DEFAULT_CONTINUE_AS_NEW_THRESHOLD,
          search_declarations: {},
          clock: -> { Time.now.utc },
          activity_interceptors: []
        )
          init_run_dependencies(
            run: run, registry: registry, ids: ids, call_guard: call_guard,
            read_only: read_only, workflow_instance: workflow_instance, clock: clock
          )
          @activity_interceptors = activity_interceptors.dup.freeze
          init_limits(
            max_concurrent_futures: max_concurrent_futures,
            max_child_depth: max_child_depth,
            continue_as_new_threshold: continue_as_new_threshold,
            search_declarations: search_declarations
          )
          init_scheduler_state(run)
          index_history(history, fallback_time: run.started_at)
          @random = Random.new(Digest::SHA256.digest(@run_id).unpack1("Q>"))
          @replaying = @command_events.any?
        end

        # Registers the root workflow Fiber and drives the deterministic multi-Fiber scheduler
        # until the root finishes or all active Fibers are blocked on unrecorded work.
        #
        # @param root_fiber [Fiber]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def drive_scheduler!(root_fiber)
          @root_task = FiberTask.new(
            id: 0,
            fiber: root_fiber,
            scope: @root_scope,
            shielded_depth: 0,
            future: nil,
            state: :ready,
            kind: :root
          )
          @all_tasks << @root_task
          @ready_queue << @root_task

          loop do
            raise @fatal_error if @fatal_error
            break if @root_done

            wake_satisfied_waiters!

            unless @ready_queue.empty?
              resume_task(@ready_queue.shift)
              next
            end

            break unless wake_next_recorded_event!
          end

          raise @fatal_error if @fatal_error

          @waiting = !@root_done
        end

        # Marks the root workflow Fiber as completed/terminated.
        #
        # @api private
        # @since 0.1.0
        def mark_root_done!
          @root_done = true
          @root_task.state = :done if @root_task
        end

        # Records a fatal replay error (`NonDeterminismError`, `IllegalCallError`) to re-raise
        # out of the scheduler loop immediately.
        #
        # @api private
        # @since 0.1.0
        def record_fatal_error!(error)
          @fatal_error ||= error
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def waiting?
          @waiting == true
        end

        # @return [WorkflowInfo]
        #
        # @api private
        # @since 0.1.0
        def info
          WorkflowInfo.new(
            workflow_id: @workflow_id,
            run_id: @run_id,
            type: @workflow_type,
            queue: @run.queue,
            started_at: @run.started_at,
            history_length: @history_length,
            continue_as_new_suggested: @history_length >= @continue_as_new_threshold,
            memo: @run.memo,
            search_attributes: Values.deep_freeze(@live_search_attributes),
            parent_run_id: @run.parent_run_id,
            continued_from_run_id: @run.continued_from_run_id,
            continuation_count: @run.continuation_count,
            child_depth: @run.child_depth,
            metadata: Values.deep_freeze(@started_metadata)
          )
        end

        # @return [Time]
        #
        # @api private
        # @since 0.1.0
        def now
          @current_time
        end

        # @return [Random]
        #
        # @api private
        # @since 0.1.0
        attr_reader :random

        # @return [String] deterministic UUID v4 string
        #
        # @api private
        # @since 0.1.0
        def uuid
          bytes = @random.bytes(16).bytes
          bytes[6] = (bytes[6] & 0x0f) | 0x40
          bytes[8] = (bytes[8] & 0x3f) | 0x80
          hex = bytes.pack("C*").unpack1("H*")
          "#{hex[0, 8]}-#{hex[8, 4]}-#{hex[12, 4]}-#{hex[16, 4]}-#{hex[20, 12]}"
        end

        # @return [String] deterministic lowercase ULID timed by {#now}
        #
        # @api private
        # @since 0.1.0
        def ulid
          @ids.deterministic_ulid(time: @current_time, random: @random)
        end

        # Spawns a deterministic child Fiber running `block` inside a new child cancellation scope.
        #
        # @return [Future]
        #
        # @api private
        # @since 0.1.0
        def async(scope: nil, &block)
          raise ArgumentError, "async requires a block" unless block

          guard_read_only_handler!

          active_futures = @all_tasks.count { |t| t.kind == :future && t.state != :done }
          if active_futures >= @max_concurrent_futures
            raise FaultSignal.new(
              Problem.validation(
                detail: "Exceeded max_concurrent_futures limit (#{@max_concurrent_futures})"
              )
            )
          end

          child_scope = scope || current_scope.spawn_child
          spawn_child_future(scope: child_scope, fn: block)
        end

        # Waits for a single {Future} to finish.
        #
        # @param future [Future]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def await_future(future)
          return if future.done?

          park_current_fiber!(:blocked_future, wake_predicate: -> { future.done? })
          check_cancellation_after_wake!
        end

        # Waits for every future in `futures` and returns their results in declared order.
        #
        # @param futures [Array<Future>]
        # @return [Array<Object>]
        #
        # @api private
        # @since 0.1.0
        def wait_all(futures)
          list = validate_futures_array!(futures, :wait_all)
          return [] if list.empty?

          unless list.all?(&:done?)
            park_current_fiber!(:blocked_future, wake_predicate: -> { list.all?(&:done?) })
            check_cancellation_after_wake!
          end

          first_failed = list.find(&:rejected?)
          raise first_failed.error if first_failed

          list.map(&:raw_value)
        end

        # Waits for the first future in `futures` to finish, optionally cancelling the rest, and
        # returns `[winning_future, result]` (or raises the winning future's error).
        #
        # @param futures [Array<Future>]
        # @param cancel_rest [Boolean]
        # @return [Array(Future, Object)]
        #
        # @api private
        # @since 0.1.0
        def wait_any(futures, cancel_rest: false)
          list = validate_futures_array!(futures, :wait_any)
          raise ArgumentError, "wait_any requires at least one Future" if list.empty?

          await_first_settled(list)
          winner = select_winning_future(list)
          cancel_losing_futures(list, winner) if cancel_rest
          raise winner.error if winner.rejected?

          [winner, winner.raw_value]
        end

        # Runs `block` inside a new child {CancellationScope}, yielding the scope handle.
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def cancellation_scope
          raise ArgumentError, "cancellation_scope requires a block" unless block_given?

          scope = current_scope.spawn_child
          with_scope(scope) { yield scope }
        end

        # Cancels `scope` and its entire subtree, recording `ScopeCancelled` and cancelling
        # pending activities, timers, and child workflows started inside `scope`.
        #
        # @param scope [CancellationScope]
        # @param reason [String, nil]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def cancel_scope(scope, reason: nil)
          return if scope.cancelled?

          reason_str = reason&.to_s
          event = next_command_event
          if event
            assert_event_type!(event, Events::SCOPE_CANCELLED, actual: "ScopeCancelled(#{scope.id})")
            if event.data["scope_id"] != scope.id
              raise NonDeterminismError,
                "Non-determinism at seq #{event.seq}: expected ScopeCancelled(#{event.data["scope_id"].inspect}), " \
                "got ScopeCancelled(#{scope.id.inspect})"
            end
            advance_command_cursor!
          else
            pause_for_read_only!
            act_seqs, timer_seqs, child_ids = collect_pending_work_for_scope(scope)
            emit_command(
              Commands::CancelScope.new(
                scope_id: scope.id,
                reason: reason_str,
                activity_seqs: act_seqs,
                timer_seqs: timer_seqs,
                child_workflow_ids: child_ids
              )
            )
          end

          scope.mark_cancelled!(reason_str)
          wake_cancelled_tasks!
        end

        # Executes `block` with a durable timeout of `seconds`, interrupting the block and
        # cancelling its pending work with {TimeoutError} (status 408) if the deadline expires.
        #
        # @param seconds [Numeric]
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def with_timeout(seconds, &block)
          raise ArgumentError, "with_timeout requires a block" unless block

          dur = validate_duration!(seconds, label: "with_timeout")
          work_scope = current_scope.spawn_child
          timer_scope = current_scope.spawn_child
          timer_future = async(scope: timer_scope) { sleep(dur) }
          work_future = async(scope: work_scope, &block)

          await_either_future(work_future, timer_future)
          return settle_work_before_timeout(work_future, timer_future, timer_scope) if work_future.done?

          handle_timeout_expiry(work_future, work_scope, dur)
        end

        # Retries `block` as plain workflow code using durable `sleep` and deterministic jitter
        # from the run's seeded `Random`.
        #
        # @param policy [RetryPolicy, Hash]
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def retrying(policy)
          raise ArgumentError, "retrying requires a block" unless block_given?

          rp = RetryPolicy.coerce(policy)
          started_at = @current_time
          attempt = 1

          loop do
            attempt_started = @current_time
            begin
              return yield(attempt)
            rescue NonDeterminismError, IllegalCallError, CancelledError, FaultSignal, ContinueAsNewSignal
              raise
            rescue StandardError => exception
              raise unless retry_workflow_block?(rp, exception, attempt, started_at, attempt_started)

              delay = rp.delay_for(attempt, random: @random)
              sleep(delay) if delay.positive?
              attempt += 1
            end
          end
        end

        # Schedules or replays an activity invocation and returns its `Dry::Monads::Result`.
        #
        # @param key [String]
        # @param input [Hash]
        # @param queue [String, nil]
        # @param retry_policy [RetryPolicy, Hash, nil]
        # @param timeouts [Timeouts, Hash, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def activity(key, input: {}, queue: nil, retry_policy: nil, timeouts: nil)
          resolved_key, component = resolve_activity_for_call!(key)
          normalized_input = validate_json!(input, label: "activity #{resolved_key} input")
          normalized_input = validate_activity_schema!(component, resolved_key, normalized_input)

          event = next_command_event
          return replay_activity(event, resolved_key) if event

          deliver_cancel_if_requested!
          schedule_new_activity(
            resolved_key: resolved_key,
            component: component,
            normalized_input: normalized_input,
            queue: queue,
            retry_policy: retry_policy,
            timeouts: timeouts
          )
        end

        # Executes a short local activity directly inside the current workflow task (outside
        # workflow Fiber guards), recording its result in history so replay never re-runs it.
        # Retries whose delay exceeds `timeout` (default 10s) continue via a durable timer.
        #
        # @param key [String]
        # @param input [Hash]
        # @param retry_policy [RetryPolicy, Hash, nil]
        # @param timeout [Numeric] cooperative monotonic TimeLimit budget (default 10s)
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def local_activity(key, input: {}, retry_policy: nil, timeout: DEFAULT_LOCAL_ACTIVITY_TIMEOUT)
          spec = prepare_local_activity_spec(key, input: input, retry_policy: retry_policy, timeout: timeout)
          started_at = @current_time
          mono_start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          attempt = 1

          loop do
            result = run_local_activity_step(spec: spec, attempt: attempt, started_at: started_at,
              mono_start: mono_start)
            return result unless result.is_a?(Array) && result.first.equal?(LOCAL_RETRY_NEXT)

            attempt = result[1] ? result[1] + 1 : attempt + 1
          end
        end

        # Schedules or replays a durable timer for `seconds` without blocking a worker thread.
        #
        # @param seconds [Numeric]
        # @return [nil]
        #
        # @api private
        # @since 0.1.0
        def sleep(seconds)
          dur = validate_duration!(seconds, label: "sleep")

          event = next_command_event
          return replay_timer(event) if event

          deliver_cancel_if_requested!
          pause_for_read_only!
          fire_at = @current_time + dur
          emit_command(Commands::ScheduleTimer.new(duration: dur, fire_at: fire_at, scope_id: current_scope.id))
          park_unrecorded!
        end

        # Waits for the oldest unconsumed signal matching `name`, with optional durable timeout.
        #
        # @param name [Symbol, String]
        # @param timeout [Numeric, nil]
        # @return [Signal, nil]
        #
        # @api private
        # @since 0.1.0
        def wait_for(name, timeout: nil)
          wait_for_any(name, timeout: timeout)
        end

        # Waits for the oldest unconsumed signal matching any of `names`, with optional durable
        # timeout.
        #
        # @param names [Array<Symbol, String>]
        # @param timeout [Numeric, nil]
        # @return [Signal, nil]
        #
        # @api private
        # @since 0.1.0
        def wait_for_any(*names, timeout: nil)
          normalized_names = normalize_signal_names!(names)
          dur = timeout.nil? ? nil : validate_duration!(timeout, label: "wait_for timeout")

          return wait_for_any_with_timeout(normalized_names, dur) unless dur.nil?

          wait_for_any_without_timeout(normalized_names)
        end

        # Starts a child workflow in the parent's task commit and returns a {ChildHandle}.
        #
        # @param type [String]
        # @param input [Hash]
        # @param id [String, nil]
        # @param parent_close [Symbol, String]
        # @param queue [String, nil]
        # @param execution_timeout [Numeric, nil]
        # @return [ChildHandle]
        #
        # @api private
        # @since 0.1.0
        def start_child(type, input: {}, id: nil, parent_close: :terminate, queue: nil, execution_timeout: nil)
          check_child_depth_limit!
          policy = normalize_parent_close_policy!(parent_close)
          resolved_type, wf_component = resolve_child_workflow!(type)
          normalized_input = validate_child_input!(wf_component, resolved_type, input)
          explicit_id = id.nil? ? nil : validate_child_id!(id)

          event = next_command_event
          return replay_start_child(event, resolved_type, explicit_id) if event

          emit_start_child_command(
            resolved_type: resolved_type, wf_component: wf_component, explicit_id: explicit_id,
            normalized_input: normalized_input, policy: policy, queue: queue,
            execution_timeout: execution_timeout
          )
        end

        # Waits for a started child workflow to finish and returns its Result.
        #
        # @param started_seq [Integer, nil]
        # @param workflow_id [String]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def await_child(started_seq, workflow_id:)
          return park_unrecorded! if started_seq.nil?

          outcome = @child_outcomes[started_seq]
          unless outcome
            deliver_cancel_if_requested!
            park_unrecorded!
          end

          park_for_event!(outcome.seq)
          check_cancellation_after_wake!
          advance_time(outcome.recorded_at)
          decode_child_outcome(outcome, workflow_id)
        end

        # Evaluates a named code patch deterministically.
        #
        # @param name [Symbol, String]
        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def patched?(name)
          patch_id = normalize_patch_name!(name)
          event = next_command_event
          if event
            if event.type == Events::MARKER_RECORDED && event.data["patch"] == patch_id
              advance_command_cursor!
              return true
            end
            return false
          end

          return true if @read_only

          emit_command(Commands::RecordMarker.new(patch: patch_id))
          true
        end

        # Consumes an optional historical patch marker without requiring it for new runs.
        #
        # @param name [Symbol, String]
        # @return [nil]
        #
        # @api private
        # @since 0.1.0
        def deprecate_patch(name)
          patch_id = normalize_patch_name!(name)
          event = next_command_event
          if event && event.type == Events::MARKER_RECORDED && event.data["patch"] == patch_id
            advance_command_cursor!
          end
          nil
        end

        # Records a custom workflow notification to publish on `mankai.workflows.custom` after
        # commit (and never again on replay).
        #
        # @param name [Symbol, String]
        # @param payload [Hash]
        # @return [nil]
        #
        # @api private
        # @since 0.1.0
        def notify(name, payload = {})
          notif_name = normalize_patch_name!(name, label: "notify name")
          normalized = validate_json!(
            payload, label: "notify #{notif_name} payload", max_bytes: Values::MAX_PAYLOAD_BYTES
          )

          event = next_command_event
          if event
            assert_event_type!(event, Events::NOTIFICATION_RECORDED, actual: "NotificationRecorded(#{notif_name})")
            if event.data["name"] != notif_name
              raise NonDeterminismError,
                "Non-determinism at seq #{event.seq}: expected NotificationRecorded(#{event.data["name"].inspect}), " \
                "got NotificationRecorded(#{notif_name.inspect})"
            end
            advance_command_cursor!
            return nil
          end

          pause_for_read_only!
          emit_command(Commands::RecordNotification.new(name: notif_name, payload: normalized))
          nil
        end

        # Records and updates declared search attributes on the current run.
        #
        # @param attrs [Hash]
        # @return [Hash]
        #
        # @api private
        # @since 0.1.0
        def upsert_search_attributes(attrs)
          event_attrs = serialize_search_attribute_upsert!(attrs)
          event = next_command_event
          if event
            assert_event_type!(event, Events::SEARCH_ATTRIBUTES_UPSERTED, actual: "SearchAttributesUpserted")
            advance_command_cursor!
            apply_search_attributes_locally(event.data["attributes"] || {})
            return Values.deep_dup(@live_search_attributes)
          end

          pause_for_read_only!
          emit_command(Commands::UpsertSearchAttributes.new(attributes: event_attrs))
          apply_search_attributes_locally(event_attrs)
          Values.deep_dup(@live_search_attributes)
        end

        # Unwinds the workflow to close this run as `continued_as_new` and start a fresh run with
        # the same `workflow_id` and `input`.
        #
        # @param input [Hash]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def continue_as_new(input)
          normalized = validate_json!(input, label: "continue_as_new input")
          if @workflow_instance
            validated = @workflow_instance.class.validate_input(normalized)
            if validated.failure?
              raise FaultSignal.new(
                Problem.validation(detail: "Invalid continue_as_new input: #{validated.failure[1].inspect}")
              )
            end
            normalized = validated.value!
          end
          pause_for_read_only!
          raise ContinueAsNewSignal, normalized
        end

        # Runs `block` once, recording its JSON-safe value in history; returns the recorded value
        # without re-running `block` on replay.
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def side_effect(&block)
          raise ArgumentError, "side_effect requires a block" unless block

          event = next_command_event
          if event
            assert_event_type!(event, Events::SIDE_EFFECT_RECORDED, actual: "SideEffectRecorded")
            advance_command_cursor!
            return Values.deep_dup(event.data["value"])
          end

          pause_for_read_only!
          raw = @call_guard ? @call_guard.pause(&block) : yield
          normalized = validate_json!(raw, label: "side_effect")
          emit_command(Commands::RecordSideEffect.new(value: normalized))
          Values.deep_dup(normalized)
        end

        # Executes `block` shielded from cancellation delivery on the current Fiber.
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def shielded
          task = @current_task
          task.shielded_depth += 1 if task
          yield
        ensure
          task.shielded_depth -= 1 if task
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def shielded?
          @current_task ? @current_task.shielded_depth.positive? : false
        end

        # Raises a {FaultSignal} to fault the workflow with a custom CNCF problem record.
        #
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def fail_workflow(type:, status: 500, title: nil, detail: nil, instance: nil, details: nil)
          guard_read_only_handler!
          normalized_details = details.nil? ? nil : validate_json!(details, label: "problem details")
          problem = Problem.new(
            type: type.to_s,
            status: status,
            title: title || type.to_s,
            detail: detail,
            instance: instance,
            details: normalized_details
          )
          raise FaultSignal.new(problem, close_reason: "faulted")
        rescue ArgumentError => exception
          raise FaultSignal.new(Problem.validation(detail: exception.message), close_reason: "faulted")
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def cancel_requested?
          @cancel_requested == true
        end

        # @return [String, nil]
        #
        # @api private
        # @since 0.1.0
        attr_reader :cancel_reason

        # Verifies that all recorded command events were consumed before the workflow returns.
        #
        # @return [void]
        # @raise [Mankai::Workflows::NonDeterminismError]
        #
        # @api private
        # @since 0.1.0
        def assert_replay_complete!
          return if @command_index >= @command_events.length

          unconsumed = @command_events[@command_index]
          raise NonDeterminismError,
            "Non-determinism at seq #{unconsumed.seq}: expected #{unconsumed.type}, " \
            "got workflow completion"
        end

        private

        # @api private
        # @since 0.1.0
        def current_scope
          @current_task&.scope || @root_scope
        end

        # @api private
        # @since 0.1.0
        def with_scope(scope)
          guard_read_only_handler!
          task = @current_task
          previous = task.scope
          task.scope = scope
          yield
        ensure
          task.scope = previous if task
        end

        # @api private
        # @since 0.1.0
        def spawn_child_future(scope:, fn:)
          @next_fiber_id += 1
          fid = @next_fiber_id
          future = Future.new(context: self, id: fid, scope: scope)
          ctx = self

          fiber = Fiber.new(blocking: false) do
            Context.with_current(ctx) do
              val = fn.call
              finish_future!(future, value: val)
            rescue NonDeterminismError, IllegalCallError => exception
              record_fatal_error!(exception)
            rescue StandardError => exception
              finish_future!(future, error: exception)
            end
          end

          enqueue_fiber_task(id: fid, fiber: fiber, scope: scope, future: future, kind: :future)
          future
        end

        # @api private
        # @since 0.1.0
        def enqueue_fiber_task(id:, fiber:, scope:, future:, kind:)
          inherited_shield = kind == :future ? (@current_task&.shielded_depth || 0) : 0
          task = FiberTask.new(
            id: id, fiber: fiber, scope: scope, shielded_depth: inherited_shield,
            future: future, state: :ready, kind: kind
          )
          @all_tasks << task
          @ready_queue << task
          task
        end

        # @api private
        # @since 0.1.0
        def finish_future!(future, value: nil, error: nil)
          @completion_counter += 1
          if error
            future.reject!(error, order: @completion_counter)
          else
            future.resolve!(value, order: @completion_counter)
          end
          @current_task.state = :done if @current_task
        end

        # @api private
        # @since 0.1.0
        def spawn_update_handler!(event)
          name = event.data["name"]
          definition = @workflow_instance&.class&.update_definition(name)
          return unless definition

          update_id = event.data["update_id"]
          data = Values.deep_dup(event.data["data"])
          should_emit = !@update_outcomes.key?(update_id) && !@read_only
          @next_fiber_id += 1
          fid = @next_fiber_id
          scope = @root_scope.spawn_child
          ctx = self

          fiber = Fiber.new(blocking: false) do
            Context.with_current(ctx) do
              run_update_handler_body(update_id: update_id, name: name, definition: definition,
                data: data, should_emit: should_emit)
            ensure
              mark_current_task_done!
            end
          end

          enqueue_fiber_task(id: fid, fiber: fiber, scope: scope, future: nil, kind: :update)
        end

        # @api private
        # @since 0.1.0
        def run_update_handler_body(update_id:, name:, definition:, data:, should_emit:)
          raw_reply = invoke_update_handler(@workflow_instance, definition.handler, data)
          emit_update_reply(update_id, name, raw_reply) if should_emit
        rescue NonDeterminismError, IllegalCallError => exception
          record_fatal_error!(exception)
        rescue FaultSignal => exception
          emit_command(Commands::FailUpdate.new(update_id: update_id, problem: exception.problem)) if should_emit
        rescue StandardError => exception
          return unless should_emit

          problem = Problem.from_exception(exception, type: "runtime", status: 500)
          emit_command(Commands::FailUpdate.new(update_id: update_id, problem: problem))
        end

        # @api private
        # @since 0.1.0
        def emit_update_reply(update_id, name, raw_reply)
          validated = Values.validate_and_normalize(
            raw_reply, label: "update #{name} reply", max_bytes: Values::MAX_PAYLOAD_BYTES
          )
          if validated.success?
            emit_command(Commands::CompleteUpdate.new(update_id: update_id, reply: validated.value!))
          else
            emit_command(Commands::FailUpdate.new(update_id: update_id, problem: validated.failure))
          end
        end

        # @api private
        # @since 0.1.0
        def mark_current_task_done!
          @current_task.state = :done if @current_task
        end

        # @api private
        # @since 0.1.0
        def invoke_update_handler(instance, handler, data)
          if handler.arity.zero?
            instance.instance_exec(&handler)
          elsif data.is_a?(Hash) && handler_accepts_kwargs?(handler)
            kwargs = data.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
            instance.instance_exec(**kwargs, &handler)
          else
            instance.instance_exec(data, &handler)
          end
        end

        # @api private
        # @since 0.1.0
        def handler_accepts_kwargs?(handler)
          kw_kinds = %i[key keyreq keyrest]
          handler.parameters.any? { |kind, _| kw_kinds.include?(kind) }
        end

        # @api private
        # @since 0.1.0
        def resume_task(task)
          return if task.state == :done

          task.state = :running
          @current_task = task
          res = task.fiber.resume
          if !task.fiber.alive?
            task.state = :done
          elsif res == :parked
            # state already set by park_* helper
          end
        ensure
          @current_task = nil
        end

        # @api private
        # @since 0.1.0
        def park_current_fiber!(state, wake_seq: nil, wake_predicate: nil)
          guard_read_only_handler!
          task = @current_task
          task.state = state
          task.wake_seq = wake_seq
          task.wake_predicate = wake_predicate
          task.wake_payload = nil
          Fiber.yield(:parked)
          task.wake_payload
        end

        # @api private
        # @since 0.1.0
        def park_for_event!(seq)
          park_current_fiber!(:blocked_event, wake_seq: seq)
        end

        # @api private
        # @since 0.1.0
        def park_unrecorded!
          @waiting = true
          park_current_fiber!(:blocked_unrecorded)
          check_cancellation_after_wake!
        end

        # @api private
        # @since 0.1.0
        def check_cancellation_after_wake!
          payload = @current_task&.wake_payload
          return unless payload.is_a?(Array) && payload.first == :scope_cancelled

          @current_task.wake_payload = nil
          raise CancelledError, payload[1]
        end

        # @api private
        # @since 0.1.0
        def wake_satisfied_waiters!
          @all_tasks.each do |task|
            next unless task.state == :blocked_future
            next unless task.wake_predicate&.call

            task.state = :ready
            task.wake_predicate = nil
            @ready_queue << task
          end
        end

        # @api private
        # @since 0.1.0
        def wake_cancelled_tasks!
          @all_tasks.each do |task|
            next if task.state == :done || task.state == :running || task.state == :ready
            next unless task.shielded_depth.zero?
            next unless task.scope.cancelled?

            task.state = :ready
            task.wake_seq = nil
            task.wake_predicate = nil
            task.wake_payload = [:scope_cancelled, task.scope.cancel_reason]
            @ready_queue << task
          end
        end

        # Finds the earliest recorded event (blocked task or pending update spawn) and wakes it.
        #
        # @return [Boolean] true if something was woken
        #
        # @api private
        # @since 0.1.0
        def wake_next_recorded_event!
          best_task = earliest_blocked_event_task
          next_update = @pending_updates.first

          if best_task && (!next_update || best_task.wake_seq <= next_update.seq)
            wake_blocked_task!(best_task)
          elsif next_update
            wake_next_update!(next_update)
          else
            false
          end
        end

        # @api private
        # @since 0.1.0
        def earliest_blocked_event_task
          @all_tasks
            .select { |t| t.state == :blocked_event && !t.wake_seq.nil? }
            .min_by { |t| [t.wake_seq, t.id] }
        end

        # @api private
        # @since 0.1.0
        def wake_blocked_task!(task)
          task.state = :ready
          task.wake_seq = nil
          @ready_queue << task
          true
        end

        # @api private
        # @since 0.1.0
        def wake_next_update!(update_event)
          @pending_updates.shift
          advance_time(update_event.recorded_at)
          spawn_update_handler!(update_event)
          true
        end

        # @api private
        # @since 0.1.0
        def index_history(history, fallback_time:)
          @history_length = history.length
          @command_events = []
          @activity_outcomes = {}
          @timer_outcomes = {}
          @child_outcomes = {}
          @update_outcomes = {}
          @pending_updates = []
          @signals = []
          @cancel_requested = false
          @cancel_reason = nil
          @current_time = fallback_time
          @started_metadata = {}

          history.each { |event| index_event(event) }
        end

        # @api private
        # @since 0.1.0
        def index_event(event)
          @command_events << event if Events::COMMAND_EVENTS.include?(event.type)
          return if index_outcome_event(event)

          index_lifecycle_event(event)
        end

        # @api private
        # @since 0.1.0
        def index_outcome_event(event)
          case event.type
          when Events::ACTIVITY_COMPLETED, Events::ACTIVITY_FAILED, Events::ACTIVITY_CANCELLED
            @activity_outcomes[event.data["scheduled_seq"]] = event
          when Events::TIMER_FIRED, Events::TIMER_CANCELLED
            @timer_outcomes[event.data["scheduled_seq"]] = event
          when Events::CHILD_WORKFLOW_COMPLETED, Events::CHILD_WORKFLOW_FAULTED, Events::CHILD_WORKFLOW_CANCELLED
            @child_outcomes[event.data["started_seq"]] = event
          when Events::UPDATE_COMPLETED, Events::UPDATE_FAULTED
            @update_outcomes[event.data["update_id"]] = event
          else
            return false
          end
          true
        end

        # @api private
        # @since 0.1.0
        def index_lifecycle_event(event)
          case event.type
          when Events::WORKFLOW_STARTED
            @current_time = event.recorded_at || @current_time
            @started_metadata = event.data["metadata"] || {}
          when Events::WORKFLOW_CANCEL_REQUESTED
            @cancel_requested = true
            @cancel_reason = event.data["reason"]
          when Events::UPDATE_ACCEPTED
            @pending_updates << event
          when Events::SIGNAL_RECEIVED
            @signals << event
          end
        end

        # @api private
        # @since 0.1.0
        def next_command_event
          @command_events[@command_index]
        end

        # @api private
        # @since 0.1.0
        def advance_command_cursor!
          @command_index += 1
          @replaying = @command_index < @command_events.length
        end

        # @api private
        # @since 0.1.0
        def emit_command(command)
          @replaying = false
          @new_commands << command
        end

        # @api private
        # @since 0.1.0
        def advance_time(time)
          @current_time = time if time && (@current_time.nil? || time > @current_time)
        end

        # @api private
        # @since 0.1.0
        def pause_for_read_only!
          return unless @read_only

          guard_read_only_handler!
          park_unrecorded!
        end

        # @api private
        # @since 0.1.0
        def guard_read_only_handler!
          return unless @read_only && @current_task.nil?

          raise IllegalCallError, "Mutating workflow commands cannot be called from a query or update validator"
        end

        # @api private
        # @since 0.1.0
        def deliver_cancel_if_requested!
          return if shielded?

          raise CancelledError, current_scope.cancel_reason if current_scope.cancelled?
          raise CancelledError, cancel_reason if cancel_requested?
        end

        # @api private
        # @since 0.1.0
        def collect_pending_work_for_scope(scope)
          act_seqs = collect_open_scope_seqs(@scope_activities, scope, @activity_outcomes)
          timer_seqs = collect_open_scope_seqs(@scope_timers, scope, @timer_outcomes)
          child_ids = collect_open_scope_children(scope)
          [act_seqs, timer_seqs, child_ids]
        end

        # @api private
        # @since 0.1.0
        def collect_open_scope_children(scope)
          ids = []
          @scope_children.each do |sid, entries|
            next unless scope.covers?(sid)

            entries.each { |seq, wf_id| ids << wf_id unless @child_outcomes.key?(seq) }
          end
          ids.uniq
        end

        # @api private
        # @since 0.1.0
        def collect_open_scope_seqs(scope_map, scope, outcomes)
          seqs = []
          scope_map.each do |sid, list|
            next unless scope.covers?(sid)

            list.each { |seq| seqs << seq unless outcomes.key?(seq) }
          end
          seqs.uniq
        end

        # @api private
        # @since 0.1.0
        def resolve_activity_for_call!(key)
          return [key.to_s, nil] unless @registry

          resolve = lambda do
            qualified = key.is_a?(String) ? @registry.qualify_activity_key(key) : key
            result = @registry.resolve_activity(key)
            raise FaultSignal.new(result.failure, close_reason: "faulted") if result.failure?

            [qualified, result.value!]
          end

          @call_guard ? @call_guard.pause(&resolve) : resolve.call
        end

        # @api private
        # @since 0.1.0
        def resolve_child_workflow!(type)
          unless (type.is_a?(String) || type.is_a?(Symbol)) && !type.to_s.empty?
            raise FaultSignal.new(
              Problem.validation(detail: "Invalid child workflow type #{type.inspect}"),
              close_reason: "faulted"
            )
          end
          type_str = type.to_s
          return [type_str, nil] unless @registry

          resolve = lambda do
            qualified = @registry.qualify_workflow_type(type_str)
            result = @registry.resolve_workflow(qualified)
            if result.failure?
              raise FaultSignal.new(
                Problem.validation(detail: "Unknown child workflow type #{type.inspect}"),
                close_reason: "faulted"
              )
            end
            [qualified, result.value!]
          end

          @call_guard ? @call_guard.pause(&resolve) : resolve.call
        end

        # @api private
        # @since 0.1.0
        def validate_child_input!(component, resolved_type, input)
          normalized = validate_json!(input, label: "child workflow #{resolved_type} input")
          return normalized unless component

          validated = component.class.validate_input(normalized)
          return validated.value! if validated.success?

          raise FaultSignal.new(
            Problem.validation(
              title: "Invalid child workflow input",
              detail: "Child workflow #{resolved_type} input failed schema validation",
              details: {"workflow" => resolved_type, "errors" => validated.failure[1]}
            ),
            close_reason: "faulted"
          )
        end

        # @api private
        # @since 0.1.0
        def validate_child_id!(id)
          res = @ids.validate_workflow_id(id)
          return res.value! if res.success?

          raise FaultSignal.new(Problem.validation(detail: "Invalid child workflow id #{id.inspect}"))
        end

        # @api private
        # @since 0.1.0
        def normalize_parent_close_policy!(policy)
          str = policy.to_s
          return str if PARENT_CLOSE_POLICIES.include?(str)

          raise FaultSignal.new(
            Problem.validation(
              detail: "Invalid parent_close policy #{policy.inspect}; expected one of #{PARENT_CLOSE_POLICIES.inspect}"
            )
          )
        end

        # @api private
        # @since 0.1.0
        def replay_activity(event, resolved_key)
          assert_activity_scheduled_match!(event, resolved_key)
          @scope_activities[event.data["scope_id"] || "0"] << event.seq unless event.data["shielded"]
          advance_command_cursor!
          outcome = @activity_outcomes[event.seq]
          handle_pending_activity_replay(event.seq) unless outcome

          park_for_event!(outcome.seq)
          check_cancellation_after_wake!
          advance_time(outcome.recorded_at)
          decode_activity_outcome(outcome)
        end

        # @api private
        # @since 0.1.0
        def assert_activity_scheduled_match!(event, resolved_key)
          assert_event_type!(event, Events::ACTIVITY_SCHEDULED, actual: "ActivityScheduled(#{resolved_key})")
          return if event.data["key"] == resolved_key

          raise NonDeterminismError,
            "Non-determinism at seq #{event.seq}: expected ActivityScheduled(#{event.data["key"].inspect}), " \
            "got ActivityScheduled(#{resolved_key.inspect})"
        end

        # @api private
        # @since 0.1.0
        def handle_pending_activity_replay(seq)
          if pending_cancellation_active?
            emit_command(Commands::CancelActivity.new(scheduled_seq: seq)) unless @read_only
            raise CancelledError, active_cancel_reason
          end
          park_unrecorded!
        end

        # @api private
        # @since 0.1.0
        def pending_cancellation_active?
          !shielded? && (current_scope.cancelled? || cancel_requested?)
        end

        # @api private
        # @since 0.1.0
        def active_cancel_reason
          current_scope.cancelled? ? current_scope.cancel_reason : cancel_reason
        end

        # @api private
        # @since 0.1.0
        def decode_activity_outcome(outcome)
          case outcome.type
          when Events::ACTIVITY_COMPLETED
            Success(Values.deep_dup(outcome.data["result"]))
          when Events::ACTIVITY_FAILED
            if outcome.data.key?("failure")
              Failure(self.class.decode_failure(outcome.data["failure"]))
            else
              Failure[:activity_failed, Problem.from_h(outcome.data["error"])]
            end
          when Events::ACTIVITY_CANCELLED
            raise CancelledError, outcome.data["reason"]
          end
        end

        # @api private
        # @since 0.1.0
        def decode_child_outcome(outcome, workflow_id)
          case outcome.type
          when Events::CHILD_WORKFLOW_COMPLETED
            Success(Values.deep_dup(outcome.data["result"]))
          when Events::CHILD_WORKFLOW_FAULTED
            Failure[:child_faulted, Problem.from_h(outcome.data["error"])]
          when Events::CHILD_WORKFLOW_CANCELLED
            Failure[:child_cancelled, outcome.data["reason"] || "Child workflow #{workflow_id} cancelled"]
          end
        end

        # @api private
        # @since 0.1.0
        def execute_local_activity_attempt(component:, resolved_key:, input:, budget:, attempt: 1)
          unless component
            raise FaultSignal.new(Problem.validation(detail: "Activity #{resolved_key} is not registered"))
          end

          kwargs = input.each_with_object({}) { |(k, v), out| out[k.to_sym] = Values.deep_dup(v) }
          time_limit = build_local_time_limit(budget, component)
          invoke = lambda do
            invoke_local_with_context_and_interceptors(component, resolved_key, kwargs, time_limit, attempt)
          end
          raw = @call_guard ? @call_guard.pause(&invoke) : invoke.call
          normalize_local_activity_return(raw, resolved_key)
        rescue StandardError => exception
          build_local_activity_exception_outcome(exception)
        end

        # @api private
        # @since 0.1.0
        def invoke_local_with_context_and_interceptors(component, resolved_key, kwargs, time_limit, attempt)
          run_local_call_without_scheduler do
            ic = InterceptorContext.new(
              phase: :activity, operation: :execute_local_activity,
              workflow_id: @workflow_id, run_id: @run_id, workflow_type: @workflow_type,
              activity_key: resolved_key, attempt: attempt, metadata: @started_metadata
            )
            InterceptorContext.run_chain(@activity_interceptors, ic) do |ctx|
              act_ctx = build_local_activity_context(resolved_key, attempt, ctx.metadata)
              ActivityContext.with_current(act_ctx) do
                invoke_local_component(component, kwargs, time_limit)
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def build_local_activity_context(resolved_key, attempt, metadata)
          record = Store::ActivityRecord.new(
            run_id: @run_id, seq: 0, key: resolved_key, queue: @run.queue, status: "running",
            attempt: attempt, retry_policy: {}, timeouts: {},
            first_scheduled_at: @current_time, scheduled_at: @current_time, started_at: @current_time,
            last_error: nil, closed_at: nil
          )
          ActivityContext.new(
            workflow_id: @workflow_id, record: record, store: nil, clock: @clock, metadata: metadata
          )
        end

        # @api private
        # @since 0.1.0
        def build_local_time_limit(budget, component)
          return nil unless defined?(Mankai::Jobs::TimeLimit)

          Mankai::Jobs::TimeLimit.new(budget, label: component.class)
        end

        # @api private
        # @since 0.1.0
        def build_local_activity_exception_outcome(exception)
          ancestors = exception_class_ancestors(exception)
          problem = Problem.from_exception(exception, type: "activity", status: 500)
          {
            retryable: !exception.is_a?(IllegalCallError),
            error_class: exception.class.name,
            error_ancestors: ancestors,
            problem: problem,
            encoded: {"outcome" => "problem", "error" => problem.to_h}
          }
        end

        # @api private
        # @since 0.1.0
        def exception_class_ancestors(exception)
          exception.class.ancestors.filter_map { |mod| mod.name if mod.is_a?(Class) }
        end

        # @api private
        # @since 0.1.0
        def run_local_call_without_scheduler
          prev_sched = current_fiber_scheduler
          restore_fiber_scheduler(nil) if prev_sched
          yield
        ensure
          restore_fiber_scheduler(prev_sched) if prev_sched
        end

        # @api private
        # @since 0.1.0
        def current_fiber_scheduler
          Fiber.respond_to?(:scheduler) ? Fiber.scheduler : nil
        end

        # @api private
        # @since 0.1.0
        def restore_fiber_scheduler(scheduler)
          Fiber.set_scheduler(scheduler) if Fiber.respond_to?(:set_scheduler)
        end

        # @api private
        # @since 0.1.0
        def invoke_local_component(component, kwargs, time_limit)
          if time_limit && accepts_time_limit?(component)
            component.call(**kwargs, time_limit: time_limit)
          elsif kwargs.empty?
            component.call
          else
            component.call(**kwargs)
          end
        end

        # @api private
        # @since 0.1.0
        def accepts_time_limit?(component)
          kw_kinds = %i[key keyreq]
          component.method(:call).parameters.any? { |kind, name| kw_kinds.include?(kind) && name == :time_limit }
        end

        # @api private
        # @since 0.1.0
        def normalize_local_activity_return(raw, resolved_key)
          if raw.is_a?(Dry::Monads::Result) && raw.failure?
            enc = self.class.encode_failure(raw.failure)
            if enc.success?
              return {retryable: false, encoded: {"outcome" => "failure", "failure" => enc.value!}}
            end

            problem = enc.failure
            return {retryable: false, problem: problem, encoded: {"outcome" => "problem", "error" => problem.to_h}}
          end

          val = raw.is_a?(Dry::Monads::Result) ? raw.value! : raw
          validated = Values.validate_and_normalize(val, label: "local_activity #{resolved_key} result")
          if validated.success?
            {retryable: false, encoded: {"outcome" => "success", "result" => validated.value!}}
          else
            problem = validated.failure
            {retryable: false, problem: problem, encoded: {"outcome" => "problem", "error" => problem.to_h}}
          end
        end

        # @api private
        # @since 0.1.0
        def decode_local_activity_outcome(encoded)
          case encoded["outcome"]
          when "success"
            Success(Values.deep_dup(encoded["result"]))
          when "failure"
            Failure(self.class.decode_failure(encoded["failure"]))
          else
            Failure[:activity_failed, Problem.from_h(encoded["error"])]
          end
        end

        # @api private
        # @since 0.1.0
        def schedule_new_activity(resolved_key:, component:, normalized_input:, queue:, retry_policy:, timeouts:)
          pause_for_read_only!
          effective_queue = resolve_activity_queue(queue, component)
          effective_policy = coerce_retry_policy(retry_policy || component&.class&.config&.retry_policy)
          effective_timeouts = coerce_timeouts(timeouts || component&.class&.config&.timeouts)
          emit_command(
            Commands::ScheduleActivity.new(
              key: resolved_key,
              input: normalized_input,
              queue: effective_queue,
              retry_policy: effective_policy,
              timeouts: effective_timeouts,
              shielded: shielded?,
              scope_id: current_scope.id
            )
          )
          park_unrecorded!
        end

        # @api private
        # @since 0.1.0
        def validate_activity_schema!(component, resolved_key, normalized_input)
          schema = component&.class&.config&.input_schema
          return normalized_input unless schema

          schema_result = schema.call(normalized_input)
          if schema_result.failure?
            raise FaultSignal.new(
              Problem.validation(
                title: "Invalid activity input",
                detail: "Activity #{resolved_key} input failed schema validation",
                details: {"activity" => resolved_key, "errors" => schema_result.errors.to_h}
              ),
              close_reason: "faulted"
            )
          end

          validate_json!(schema_result.to_h, label: "activity #{resolved_key} input")
        end

        # @api private
        # @since 0.1.0
        def resolve_activity_queue(explicit_queue, component)
          value = explicit_queue || component_config(component)&.queue || "default"
          return value if value.is_a?(String) && !value.empty? && Values.utf8_compatible?(value)

          raise FaultSignal.new(Problem.validation(detail: "Invalid activity queue #{value.inspect}"))
        end

        # @api private
        # @since 0.1.0
        def component_config(component)
          component&.class&.config
        end

        # @api private
        # @since 0.1.0
        def coerce_retry_policy(value)
          RetryPolicy.coerce(value)
        rescue ArgumentError => exception
          raise FaultSignal.new(Problem.validation(detail: exception.message))
        end

        # @api private
        # @since 0.1.0
        def coerce_timeouts(value)
          Timeouts.coerce(value)
        rescue ArgumentError => exception
          raise FaultSignal.new(Problem.validation(detail: exception.message))
        end

        # @api private
        # @since 0.1.0
        def replay_timer(event)
          assert_event_type!(event, Events::TIMER_SCHEDULED, actual: "TimerScheduled")
          @scope_timers[event.data["scope_id"] || "0"] << event.seq
          advance_command_cursor!
          outcome = @timer_outcomes[event.seq]
          handle_pending_timer_replay(event.seq) unless outcome

          park_for_event!(outcome.seq)
          check_cancellation_after_wake!
          advance_time(outcome.recorded_at)
          raise CancelledError, outcome.data["reason"] if outcome.type == Events::TIMER_CANCELLED && !shielded?

          nil
        end

        # @api private
        # @since 0.1.0
        def handle_pending_timer_replay(seq)
          if pending_cancellation_active?
            reason = active_cancel_reason
            emit_command(Commands::CancelTimer.new(scheduled_seq: seq, reason: reason)) unless @read_only
            raise CancelledError, reason
          end
          park_unrecorded!
        end

        # @api private
        # @since 0.1.0
        def wait_for_any_without_timeout(names)
          loop do
            event = next_command_event
            if event
              result = replay_signal_without_timeout_event(event, names)
              return result unless result.equal?(LOCAL_RETRY_NEXT)

              next
            end

            result = consume_matching_signal_or_park(names)
            return result unless result.equal?(LOCAL_RETRY_NEXT)
          end
        end

        # @api private
        # @since 0.1.0
        def replay_signal_without_timeout_event(event, names)
          if event.type == Events::SIGNAL_CONSUMED && names.include?(event.data["name"])
            return park_for_earlier_update(event.seq) if earlier_pending_update?(event.seq)

            return replay_consumed_signal(event, names)
          end

          deliver_cancel_if_requested!
          return park_for_other_fiber_signal(event, names) if @all_tasks.length > 1 || @pending_updates.any?

          assert_event_type!(event, Events::SIGNAL_CONSUMED, actual: "SignalConsumed(#{names.join(", ")})")
        end

        # @api private
        # @since 0.1.0
        def park_for_other_fiber_signal(event, names)
          matching = find_unconsumed_signal(names)
          if matching && (matching.seq > event.seq || earlier_pending_update?(matching.seq))
            park_for_event!(matching.seq)
            check_cancellation_after_wake!
            return LOCAL_RETRY_NEXT
          elsif matching.nil?
            park_unrecorded!
            check_cancellation_after_wake!
            return LOCAL_RETRY_NEXT
          end

          assert_event_type!(event, Events::SIGNAL_CONSUMED, actual: "SignalConsumed(#{names.join(", ")})")
        end

        # @api private
        # @since 0.1.0
        def consume_matching_signal_or_park(names)
          deliver_cancel_if_requested!
          matching = find_unconsumed_signal(names)
          if matching
            return park_for_earlier_update(matching.seq) if earlier_pending_update?(matching.seq)

            return consume_live_signal(matching)
          end

          park_unrecorded!
          check_cancellation_after_wake!
          LOCAL_RETRY_NEXT
        end

        # @api private
        # @since 0.1.0
        def park_for_earlier_update(seq)
          park_for_event!(seq)
          check_cancellation_after_wake!
          LOCAL_RETRY_NEXT
        end

        # @api private
        # @since 0.1.0
        def wait_for_any_with_timeout(names, duration)
          loop do
            event = next_command_event
            if event
              result = replay_signal_with_timeout_event(event, names)
              return result unless result.equal?(LOCAL_RETRY_NEXT)

              next
            end

            result = consume_signal_or_schedule_wait_timer(names, duration)
            return result unless result.equal?(LOCAL_RETRY_NEXT)
          end
        end

        # @api private
        # @since 0.1.0
        def replay_signal_with_timeout_event(event, names)
          if matching_signal_consumed?(event, names)
            return park_for_earlier_update(event.seq) if earlier_pending_update?(event.seq)

            return replay_consumed_signal(event, names)
          end
          return replay_wait_with_timeout(event, names) if matching_timer_for_scope?(event)

          deliver_cancel_if_requested!
          return park_for_other_fiber_signal(event, names) if @all_tasks.length > 1 || @pending_updates.any?

          handle_unexpected_wait_event!(event, names)
        end

        # @api private
        # @since 0.1.0
        def matching_signal_consumed?(event, names)
          event&.type == Events::SIGNAL_CONSUMED && names.include?(event.data["name"])
        end

        # @api private
        # @since 0.1.0
        def matching_timer_for_scope?(event)
          event.type == Events::TIMER_SCHEDULED && (event.data["scope_id"] || "0") == current_scope.id
        end

        # @api private
        # @since 0.1.0
        def consume_signal_or_schedule_wait_timer(names, duration)
          deliver_cancel_if_requested!
          matching = find_unconsumed_signal(names)
          if matching
            return park_for_earlier_update(matching.seq) if earlier_pending_update?(matching.seq)

            return consume_live_signal(matching)
          end

          pause_for_read_only!
          emit_command(
            Commands::ScheduleTimer.new(
              duration: duration, fire_at: @current_time + duration, scope_id: current_scope.id
            )
          )
          park_unrecorded!
          check_cancellation_after_wake!
          LOCAL_RETRY_NEXT
        end

        # @api private
        # @since 0.1.0
        def earlier_pending_update?(seq)
          !@pending_updates.empty? && @pending_updates.first.seq < seq
        end

        # @api private
        # @since 0.1.0
        def handle_unexpected_wait_event!(event, names)
          assert_event_type!(event, Events::TIMER_SCHEDULED, actual: "wait_for(#{names.join(", ")})")
        end

        # @api private
        # @since 0.1.0
        def replay_wait_with_timeout(timer_event, names)
          @scope_timers[timer_event.data["scope_id"] || "0"] << timer_event.seq
          advance_command_cursor!
          timer_outcome = @timer_outcomes[timer_event.seq]
          park_for_wait_with_timeout!(timer_outcome, names)
          settle_wait_with_timeout(timer_event, timer_outcome, names)
        end

        # @api private
        # @since 0.1.0
        def park_for_wait_with_timeout!(timer_outcome, names)
          parked_seq = 0
          loop do
            target_seq = wait_with_timeout_wake_seq(timer_outcome, names)
            break if target_seq.nil? || target_seq <= parked_seq

            parked_seq = target_seq
            park_for_event!(target_seq)
            check_cancellation_after_wake!
          end
        end

        # @api private
        # @since 0.1.0
        def wait_with_timeout_wake_seq(timer_outcome, names)
          matching = find_unconsumed_signal(names)
          [timer_outcome&.seq, matching&.seq].compact.min
        end

        # @api private
        # @since 0.1.0
        def settle_wait_with_timeout(timer_event, timer_outcome, names)
          next_cmd = next_command_event
          return replay_consumed_signal(next_cmd, names) if signal_consumed_for_wait?(next_cmd, timer_outcome, names)
          return settle_cancelled_wait_timer(timer_outcome) if timer_outcome&.type == Events::TIMER_CANCELLED

          matched = replay_wait_signal_before_timer(timer_event, timer_outcome, names)
          return matched unless matched.equal?(LOCAL_RETRY_NEXT)
          return settle_fired_wait_timer(timer_outcome) if timer_outcome&.type == Events::TIMER_FIRED

          handle_pending_timer_replay(timer_event.seq)
        end

        # @api private
        # @since 0.1.0
        def signal_consumed_for_wait?(next_cmd, timer_outcome, names)
          return false unless timer_outcome && matching_signal_consumed?(next_cmd, names)

          sig_seq = next_cmd.data["signal_seq"] || find_signal_event_for_consumed(next_cmd)&.seq
          signal_preceded_timer_outcome?(sig_seq, timer_outcome, next_cmd.seq)
        end

        # @api private
        # @since 0.1.0
        def signal_preceded_timer_outcome?(sig_seq, timer_outcome, consumed_seq)
          case timer_outcome.type
          when Events::TIMER_FIRED
            !sig_seq.nil? && sig_seq < timer_outcome.seq
          when Events::TIMER_CANCELLED
            timer_outcome.seq < consumed_seq && (sig_seq.nil? || sig_seq < timer_outcome.seq)
          else
            false
          end
        end

        # @api private
        # @since 0.1.0
        def settle_cancelled_wait_timer(timer_outcome)
          advance_time(timer_outcome.recorded_at)
          raise CancelledError, timer_outcome.data["reason"] unless shielded?

          nil
        end

        # @api private
        # @since 0.1.0
        def replay_wait_signal_before_timer(timer_event, timer_outcome, names)
          matching = find_unconsumed_signal(names)
          return LOCAL_RETRY_NEXT unless matching && (timer_outcome.nil? || matching.seq < timer_outcome.seq)
          return consume_live_signal(matching) if timer_outcome

          consume_live_signal_and_cancel_timer(matching, timer_event.seq)
        end

        # @api private
        # @since 0.1.0
        def settle_fired_wait_timer(timer_outcome)
          advance_time(timer_outcome.recorded_at)
          nil
        end

        # @api private
        # @since 0.1.0
        def replay_consumed_signal(event, expected_names)
          sig_name = event.data["name"]
          unless expected_names.include?(sig_name)
            raise NonDeterminismError,
              "Non-determinism at seq #{event.seq}: expected signal in #{expected_names.inspect}, " \
              "got #{sig_name.inspect}"
          end

          advance_command_cursor!
          signal_event = find_signal_event_for_consumed(event)
          @consumed_signal_seqs[signal_event.seq] = true if signal_event
          advance_time(signal_event.recorded_at) if signal_event
          build_signal_value(signal_event, event)
        end

        # @api private
        # @since 0.1.0
        def find_signal_event_for_consumed(consumed_event)
          sig_id = consumed_event.data["signal_id"]
          @signals.find { |sig| sig.data["signal_id"] == sig_id }
        end

        # @api private
        # @since 0.1.0
        def build_signal_value(signal_event, consumed_event)
          Signal.new(
            id: consumed_event.data["signal_id"],
            name: consumed_event.data["name"],
            data: signal_event ? Values.deep_dup(signal_event.data["data"]) : nil,
            received_at: signal_event ? signal_event.recorded_at : consumed_event.recorded_at
          )
        end

        # @api private
        # @since 0.1.0
        def find_unconsumed_signal(names)
          @signals.find do |sig|
            !@consumed_signal_seqs.key?(sig.seq) && names.include?(sig.data["name"])
          end
        end

        # @api private
        # @since 0.1.0
        def consume_live_signal(signal_event)
          pause_for_read_only!
          @consumed_signal_seqs[signal_event.seq] = true
          advance_time(signal_event.recorded_at)
          emit_command(
            Commands::ConsumeSignal.new(
              signal_id: signal_event.data["signal_id"],
              name: signal_event.data["name"],
              signal_seq: signal_event.seq
            )
          )
          Signal.new(
            id: signal_event.data["signal_id"],
            name: signal_event.data["name"],
            data: Values.deep_dup(signal_event.data["data"]),
            received_at: signal_event.recorded_at
          )
        end

        # @api private
        # @since 0.1.0
        def consume_live_signal_and_cancel_timer(signal_event, timer_seq)
          pause_for_read_only!
          emit_command(Commands::CancelTimer.new(scheduled_seq: timer_seq, reason: nil))
          consume_live_signal(signal_event)
        end

        # @api private
        # @since 0.1.0
        def apply_search_attributes_locally(event_attrs)
          without_call_guard do
            event_attrs.each do |name, entry|
              val = SearchAttributes.deserialize_from_event(entry["type"], entry["value"])
              if val.nil?
                @live_search_attributes.delete(name)
              else
                @live_search_attributes[name] = val
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def without_call_guard(&block)
          @call_guard ? @call_guard.pause(&block) : yield
        end

        # @api private
        # @since 0.1.0
        def assert_event_type!(event, expected_type, actual:)
          return if event.type == expected_type

          raise NonDeterminismError,
            "Non-determinism at seq #{event.seq}: expected #{event.type}, got #{actual}"
        end

        # @api private
        # @since 0.1.0
        def validate_json!(value, label:, max_bytes: nil)
          validated = Values.validate_and_normalize(value, label: label, max_bytes: max_bytes)
          return validated.value! if validated.success?

          raise FaultSignal.new(validated.failure, close_reason: "faulted")
        end

        # @api private
        # @since 0.1.0
        def validate_duration!(seconds, label:)
          unless (seconds.is_a?(Integer) || seconds.is_a?(Float)) && seconds.finite? && seconds.positive? &&
                 seconds <= Timeouts::MAX_SECONDS
            detail = "#{label} duration must be a finite positive number <= #{Timeouts::MAX_SECONDS}, " \
              "got #{seconds.inspect}"
            raise FaultSignal.new(Problem.validation(detail: detail))
          end

          seconds.to_f
        end

        # @api private
        # @since 0.1.0
        def normalize_signal_names!(names)
          flat = names.flatten
          if flat.empty?
            raise FaultSignal.new(Problem.validation(detail: "wait_for requires at least one signal name"))
          end

          flat.map do |name|
            unless (name.is_a?(Symbol) || name.is_a?(String)) && !name.to_s.empty?
              raise FaultSignal.new(
                Problem.validation(detail: "signal name must be a non-empty Symbol or String, got #{name.inspect}")
              )
            end
            name.to_s
          end
        end

        # @api private
        # @since 0.1.0
        def normalize_patch_name!(name, label: "patch name")
          unless (name.is_a?(Symbol) || name.is_a?(String)) && !name.to_s.empty? && Values.utf8_compatible?(name.to_s)
            raise FaultSignal.new(
              Problem.validation(detail: "#{label} must be a non-empty UTF-8 Symbol or String, got #{name.inspect}")
            )
          end

          name.to_s
        end

        # @api private
        # @since 0.1.0
        def validate_futures_array!(futures, method_name)
          unless futures.is_a?(Array) && futures.all?(Future)
            raise ArgumentError, "#{method_name} expects an Array of Future objects"
          end

          futures
        end

        # @api private
        # @since 0.1.0
        def exception_problem_type(exception)
          return exception.problem.type if exception.respond_to?(:problem) && exception.problem.respond_to?(:type)

          nil
        end

        # @api private
        # @since 0.1.0
        def init_run_dependencies(run:, registry:, ids:, call_guard:, read_only:, workflow_instance:, clock:)
          @run = run
          @workflow_id = run.workflow_id
          @run_id = run.run_id
          @workflow_type = run.type
          @registry = registry
          @ids = ids
          @call_guard = call_guard
          @read_only = read_only
          @workflow_instance = workflow_instance
          @clock = clock
        end

        # @api private
        # @since 0.1.0
        def init_limits(max_concurrent_futures:, max_child_depth:, continue_as_new_threshold:, search_declarations:)
          @max_concurrent_futures = max_concurrent_futures
          @max_child_depth = max_child_depth
          @continue_as_new_threshold = continue_as_new_threshold
          @search_declarations = search_declarations || {}
        end

        # @api private
        # @since 0.1.0
        def init_scheduler_state(run)
          init_scope_tracking(run)
          @next_fiber_id = 0
          @completion_counter = 0
          @ready_queue = []
          @all_tasks = []
          @current_task = nil
          @root_task = nil
          @root_done = false
          @fatal_error = nil
        end

        # @api private
        # @since 0.1.0
        def init_scope_tracking(run)
          @new_commands = []
          @command_index = 0
          @consumed_signal_seqs = {}
          @live_search_attributes = Values.deep_dup(run.search_attributes || {})
          @root_scope = CancellationScope.new(context: self, id: "0")
          @scope_activities = Hash.new { |h, k| h[k] = [] }
          @scope_timers = Hash.new { |h, k| h[k] = [] }
          @scope_children = Hash.new { |h, k| h[k] = [] }
        end

        # @api private
        # @since 0.1.0
        def await_first_settled(list)
          return if list.any?(&:done?)

          park_current_fiber!(:blocked_future, wake_predicate: -> { list.any?(&:done?) })
          check_cancellation_after_wake!
        end

        # @api private
        # @since 0.1.0
        def select_winning_future(list)
          list.select(&:done?).min_by { |f| [f.completion_order || Float::INFINITY, f.id] }
        end

        # @api private
        # @since 0.1.0
        def cancel_losing_futures(list, winner)
          list.each { |f| f.cancel("wait_any winner finished") unless f.equal?(winner) || f.done? }
        end

        # @api private
        # @since 0.1.0
        def await_either_future(work_future, timer_future)
          return if work_future.done? || timer_future.done?

          park_current_fiber!(:blocked_future, wake_predicate: -> { work_future.done? || timer_future.done? })
          check_cancellation_after_wake!
        end

        # @api private
        # @since 0.1.0
        def settle_work_before_timeout(work_future, timer_future, timer_scope)
          timer_scope.cancel("with_timeout completed") unless timer_future.done?
          raise work_future.error if work_future.rejected?

          work_future.raw_value
        end

        # @api private
        # @since 0.1.0
        def handle_timeout_expiry(work_future, work_scope, dur)
          work_scope.cancel("timeout") unless work_future.done?
          park_current_fiber!(:blocked_future, wake_predicate: -> { work_future.done? }) unless work_future.done?
          raise TimeoutError.new(
            "Workflow block timed out after #{dur}s",
            problem: Problem.timeout(detail: "Workflow block timed out after #{dur}s")
          )
        end

        # @api private
        # @since 0.1.0
        def retry_workflow_block?(policy, exception, attempt, started_at, attempt_started)
          policy.retry?(
            attempt: attempt,
            error_class: exception.class.name,
            error_ancestors: exception_class_ancestors(exception),
            error_type: exception_problem_type(exception),
            elapsed: (@current_time - started_at).to_f,
            attempt_elapsed: (@current_time - attempt_started).to_f
          )
        end

        # @api private
        # @since 0.1.0
        def prepare_local_activity_spec(key, input:, retry_policy:, timeout:)
          resolved_key, component = resolve_activity_for_call!(key)
          normalized = validate_json!(input, label: "local_activity #{resolved_key} input")
          validated = validate_activity_schema!(component, resolved_key, normalized)
          {
            resolved_key: resolved_key,
            component: component,
            input: validated,
            budget: validate_duration!(timeout, label: "local_activity timeout"),
            retry_policy: coerce_retry_policy(retry_policy || component_config(component)&.retry_policy)
          }
        end

        # @api private
        # @since 0.1.0
        def replay_local_activity_event(event, resolved_key)
          if event.type == Events::LOCAL_ACTIVITY_RECORDED
            assert_local_activity_key_match!(event, resolved_key)
            advance_command_cursor!
            return decode_local_activity_outcome(event.data["outcome"])
          elsif event.type == Events::TIMER_SCHEDULED
            replay_timer(event)
            return [LOCAL_RETRY_NEXT, event.data["local_attempt"]]
          end

          assert_event_type!(event, Events::LOCAL_ACTIVITY_RECORDED,
            actual: "LocalActivityRecorded(#{resolved_key})")
        end

        # @api private
        # @since 0.1.0
        def assert_local_activity_key_match!(event, resolved_key)
          return if event.data["key"] == resolved_key

          raise NonDeterminismError,
            "Non-determinism at seq #{event.seq}: expected LocalActivityRecorded(" \
            "#{event.data["key"].inspect}), got LocalActivityRecorded(#{resolved_key.inspect})"
        end

        # @api private
        # @since 0.1.0
        def run_local_activity_step(spec:, attempt:, started_at:, mono_start:)
          event = next_command_event
          return replay_local_activity_event(event, spec[:resolved_key]) if event

          deliver_cancel_if_requested!
          pause_for_read_only!
          outcome = execute_local_activity_attempt(
            component: spec[:component], resolved_key: spec[:resolved_key],
            input: spec[:input], budget: spec[:budget], attempt: attempt
          )
          if schedule_local_activity_retry?(outcome, spec: spec, attempt: attempt,
            started_at: started_at, mono_start: mono_start)
            return [LOCAL_RETRY_NEXT, attempt]
          end

          emit_command(Commands::RecordLocalActivity.new(key: spec[:resolved_key], outcome: outcome[:encoded]))
          decode_local_activity_outcome(outcome[:encoded])
        end

        # @api private
        # @since 0.1.0
        def schedule_local_activity_retry?(outcome, spec:, attempt:, started_at:, mono_start:)
          return false unless outcome[:retryable]

          mono_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - mono_start
          return false unless local_activity_retry_allowed?(outcome, spec, attempt, started_at, mono_elapsed)

          delay = local_activity_retry_delay(spec, attempt)
          if delay > spec[:budget] || (mono_elapsed + delay) > spec[:budget] || mono_elapsed >= spec[:budget]
            spill_local_activity_retry!(delay, attempt)
          end
          true
        end

        # @api private
        # @since 0.1.0
        def local_activity_retry_allowed?(outcome, spec, attempt, started_at, mono_elapsed)
          spec[:retry_policy].retry?(
            attempt: attempt,
            error_class: outcome[:error_class],
            error_ancestors: outcome[:error_ancestors],
            error_type: outcome[:problem].type,
            elapsed: (@current_time - started_at).to_f + mono_elapsed
          )
        end

        # @api private
        # @since 0.1.0
        def local_activity_retry_delay(spec, attempt)
          seed = Digest::SHA256.digest("#{@run_id}:local:#{spec[:resolved_key]}:#{attempt}").unpack1("Q>")
          spec[:retry_policy].delay_for(attempt, random: Random.new(seed))
        end

        # @api private
        # @since 0.1.0
        def spill_local_activity_retry!(delay, attempt)
          spill_delay = [delay, 0.001].max
          emit_command(
            Commands::ScheduleTimer.new(
              duration: spill_delay, fire_at: @current_time + spill_delay,
              scope_id: current_scope.id, local_attempt: attempt
            )
          )
          park_unrecorded!
        end

        # @api private
        # @since 0.1.0
        def check_child_depth_limit!
          return unless @run.child_depth + 1 > @max_child_depth

          raise FaultSignal.new(Problem.validation(detail: "Exceeded max_child_depth (#{@max_child_depth})"))
        end

        # @api private
        # @since 0.1.0
        def replay_start_child(event, resolved_type, explicit_id)
          assert_event_type!(event, Events::CHILD_WORKFLOW_STARTED, actual: "ChildWorkflowStarted(#{resolved_type})")
          recorded_id = event.data["child_workflow_id"]
          if event.data["type"] != resolved_type || (explicit_id && recorded_id != explicit_id)
            raise NonDeterminismError,
              "Non-determinism at seq #{event.seq}: expected ChildWorkflowStarted(#{event.data["type"]}, " \
              "#{recorded_id}), got (#{resolved_type}, #{explicit_id || recorded_id})"
          end
          @ids.generate_workflow_id(time: @current_time, random: @random) if explicit_id.nil?
          advance_command_cursor!
          @scope_children[event.data["scope_id"] || "0"] << [event.seq, recorded_id]
          ChildHandle.new(context: self, workflow_id: recorded_id, type: resolved_type, started_seq: event.seq)
        end

        # @api private
        # @since 0.1.0
        def emit_start_child_command(
          resolved_type:, wf_component:, explicit_id:, normalized_input:, policy:, queue:, execution_timeout:
        )
          deliver_cancel_if_requested!
          pause_for_read_only!
          child_id = explicit_id || @ids.generate_workflow_id(time: @current_time, random: @random)
          cfg = component_config(wf_component)
          effective_timeout = execution_timeout.nil? ? cfg&.execution_timeout : execution_timeout
          emit_command(
            Commands::StartChildWorkflow.new(
              type: resolved_type, workflow_id: child_id, input: normalized_input,
              queue: queue || cfg&.queue || @run.queue, parent_close_policy: policy,
              execution_timeout: effective_timeout, scope_id: current_scope.id
            )
          )
          ChildHandle.new(context: self, workflow_id: child_id, type: resolved_type, started_seq: nil)
        end

        # @api private
        # @since 0.1.0
        def serialize_search_attribute_upsert!(attrs)
          res = without_call_guard { SearchAttributes.normalize_attributes(attrs, @search_declarations) }
          if res.failure?
            code, detail = res.failure
            problem_type = code == :undeclared ? "configuration" : "validation"
            msg = code == :undeclared ? "Undeclared search attribute #{detail.inspect}" : detail.to_s
            raise FaultSignal.new(
              Problem.new(type: problem_type, status: 400, title: problem_type.capitalize, detail: msg)
            )
          end

          res.value!.transform_values do |entry|
            {"type" => entry["type"], "value" => SearchAttributes.serialize_for_event(entry["type"], entry["value"])}
          end
        end
      end
    end
  end
end
