# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    module Engine
      # Replays a workflow's history in an isolated per-task `workflow.dup` inside non-blocking
      # Fibers protected by {FiberScheduler} and optional {CallGuard}.
      #
      # @api private
      # @since 0.1.0
      class Replayer
        include Dry::Monads[:result]

        # Immutable outcome of replaying one workflow task.
        #
        # @api private
        # @since 0.1.0
        ReplayOutcome = Data.define(:commands, :waiting, :workflow_instance, :context) do
          # @api private
          # @since 0.1.0
          def initialize(commands:, waiting:, workflow_instance:, context: nil)
            super
          end
        end

        # @param ids [IDs]
        # @param guard_calls [Boolean] enable thread-scoped TracePoint call guard
        # @param allowlist [Array<String>] extra allow-listed paths for {CallGuard}
        # @param logger [Object, nil]
        # @param max_concurrent_futures [Integer]
        # @param max_child_depth [Integer]
        # @param continue_as_new_threshold [Integer]
        # @param search_declarations [Hash{String => Symbol}]
        # @param clock [#call]
        # @param activity_interceptors [Array<#call>]
        #
        # @api private
        # @since 0.1.0
        def initialize(
          ids: IDs.new,
          guard_calls: false,
          allowlist: [],
          logger: nil,
          max_concurrent_futures: Context::DEFAULT_MAX_CONCURRENT_FUTURES,
          max_child_depth: Context::DEFAULT_MAX_CHILD_DEPTH,
          continue_as_new_threshold: Context::DEFAULT_CONTINUE_AS_NEW_THRESHOLD,
          search_declarations: {},
          clock: -> { Time.now.utc },
          activity_interceptors: []
        )
          @ids = ids
          @guard_calls = guard_calls
          @allowlist = allowlist.dup.freeze
          @logger = logger
          @max_concurrent_futures = max_concurrent_futures
          @max_child_depth = max_child_depth
          @continue_as_new_threshold = continue_as_new_threshold
          @search_declarations = search_declarations || {}
          @clock = clock
          @activity_interceptors = activity_interceptors.dup.freeze
        end

        # Replays `history` against a duped copy of `workflow` and returns the new commands
        # produced by this task.
        #
        # @param workflow [Workflow]
        # @param run [RunDescription]
        # @param history [Array<HistoryEvent>]
        # @param registry [Registry, nil]
        # @param guard_calls [Boolean, nil] override instance default
        # @param read_only [Boolean]
        # @return [ReplayOutcome]
        # @raise [Mankai::Workflows::NonDeterminismError]
        # @raise [Mankai::Workflows::IllegalCallError]
        #
        # @api private
        # @since 0.1.0
        def call(workflow:, run:, history:, registry: nil, guard_calls: nil, read_only: false)
          instance = workflow.dup
          use_guard = guard_calls.nil? ? @guard_calls : guard_calls
          workflow_name = workflow.class.name || run.type
          call_guard =
            if use_guard
              CallGuard.new(workflow_name: workflow_name, allowlist: @allowlist, logger: @logger)
            end
          context = Context.new(
            run: run,
            history: history,
            registry: registry,
            ids: @ids,
            call_guard: call_guard,
            read_only: read_only,
            workflow_instance: instance,
            max_concurrent_futures: @max_concurrent_futures,
            max_child_depth: @max_child_depth,
            continue_as_new_threshold: @continue_as_new_threshold,
            search_declarations: @search_declarations,
            clock: @clock,
            activity_interceptors: @activity_interceptors
          )

          run_in_fiber(
            instance: instance,
            input: run.input || {},
            context: context,
            workflow_name: workflow_name,
            call_guard: call_guard,
            read_only: read_only
          )

          ReplayOutcome.new(
            commands: context.new_commands.dup.freeze,
            waiting: context.waiting?,
            workflow_instance: instance,
            context: context
          )
        end

        # Replays committed history in read-only mode and evaluates a declared query handler on
        # the isolated workflow instance without recording any events or mutating state.
        #
        # @param workflow [Workflow]
        # @param run [RunDescription]
        # @param history [Array<HistoryEvent>]
        # @param query_name [Symbol, String]
        # @param args [Array<Object>]
        # @param kwargs [Hash]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def query(workflow:, run:, history:, query_name:, args: [], kwargs: {})
          handler = workflow.class.query_handler(query_name)
          return Failure(:unknown_query) unless handler

          outcome = call(workflow: workflow, run: run, history: history, registry: nil, read_only: true)
          raw = Context.with_current(outcome.context) do
            invoke_query_handler(outcome.workflow_instance, handler, args, kwargs)
          end
          validated = Values.validate_and_normalize(raw, label: "query #{query_name}")
          return Failure[:invalid_query_result, validated.failure] if validated.failure?

          Success(validated.value!)
        end

        # Replays committed history in read-only mode and runs a declared update's optional
        # validator against the isolated workflow instance without recording any events.
        #
        # @param workflow [Workflow]
        # @param run [RunDescription]
        # @param history [Array<HistoryEvent>]
        # @param update_name [Symbol, String]
        # @param data [Hash]
        # @return [Dry::Monads::Result] Success(:ok) or Failure[:rejected, reason]
        #
        # @api private
        # @since 0.1.0
        def validate_update(workflow:, run:, history:, update_name:, data:)
          definition = workflow.class.update_definition(update_name)
          return Failure(:unknown_update) unless definition
          return Success(:ok) unless definition.validator

          outcome = call(workflow: workflow, run: run, history: history, registry: nil, read_only: true)
          raw = Context.with_current(outcome.context) do
            invoke_validator(outcome.workflow_instance, definition.validator, data)
          end
          return Failure[:rejected, raw.failure] if raw.is_a?(Dry::Monads::Result) && raw.failure?

          Success(:ok)
        rescue NonDeterminismError, IllegalCallError
          raise
        rescue StandardError => exception
          Failure[:rejected, exception.message]
        end

        private

        # @api private
        # @since 0.1.0
        def run_in_fiber(instance:, input:, context:, workflow_name:, call_guard:, read_only:)
          scheduler = FiberScheduler.new(workflow_name: workflow_name)
          root_fiber = build_workflow_fiber(instance: instance, input: input, context: context, read_only: read_only)

          with_fiber_scheduler(scheduler) do
            if call_guard
              call_guard.guard { context.drive_scheduler!(root_fiber) }
            else
              context.drive_scheduler!(root_fiber)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def build_workflow_fiber(instance:, input:, context:, read_only:)
          Fiber.new(blocking: false) do
            Context.with_current(context) do
              execute_workflow_body(instance: instance, input: input, context: context, read_only: read_only)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def execute_workflow_body(instance:, input:, context:, read_only:)
          raw_result = invoke_run(instance, input)
          context.assert_replay_complete!
          record_completion(context, raw_result) unless read_only
          context.mark_root_done!
        rescue NonDeterminismError, IllegalCallError => exception
          context.record_fatal_error!(exception)
        rescue Context::ContinueAsNewSignal => exception
          context.append_command(Commands::ContinueAsNew.new(input: exception.input)) unless read_only
          context.mark_root_done!
        rescue StandardError => exception
          record_workflow_exception(context, exception) unless read_only
          context.mark_root_done!
        end

        # @api private
        # @since 0.1.0
        def record_completion(context, raw_result)
          validated = Values.validate_and_normalize(raw_result, label: "result")
          command =
            if validated.success?
              Commands::CompleteWorkflow.new(result: validated.value!)
            else
              Commands::FailWorkflow.new(problem: validated.failure, close_reason: "faulted")
            end
          context.append_command(command)
        end

        # @api private
        # @since 0.1.0
        def record_workflow_exception(context, exception)
          command =
            case exception
            when Context::FaultSignal
              Commands::FailWorkflow.new(problem: exception.problem, close_reason: exception.close_reason)
            when CancelledError
              Commands::CancelWorkflow.new(reason: exception.reason)
            when TimeoutError
              Commands::FailWorkflow.new(problem: exception.problem, close_reason: "faulted")
            when ActivityFailedError
              problem = exception.problem || Problem.activity(detail: exception.message)
              Commands::FailWorkflow.new(problem: problem, close_reason: "faulted")
            else
              problem = Problem.from_exception(exception, type: "runtime", status: 500)
              Commands::FailWorkflow.new(problem: problem, close_reason: "faulted")
            end
          context.append_command(command)
        end

        # @api private
        # @since 0.1.0
        def invoke_run(instance, input)
          kwargs = symbolize_top_level_keys(input)
          if kwargs.empty?
            instance.run
          else
            instance.run(**kwargs)
          end
        end

        # @api private
        # @since 0.1.0
        def invoke_query_handler(instance, handler, args, kwargs)
          if args.empty? && kwargs.empty?
            instance.instance_exec(&handler)
          elsif kwargs.empty?
            instance.instance_exec(*args, &handler)
          else
            instance.instance_exec(*args, **kwargs, &handler)
          end
        end

        # @api private
        # @since 0.1.0
        def invoke_validator(instance, validator, data)
          if validator.arity.zero?
            instance.instance_exec(&validator)
          elsif data.is_a?(Hash) && validator_accepts_kwargs?(validator)
            instance.instance_exec(**symbolize_top_level_keys(data), &validator)
          else
            instance.instance_exec(Values.deep_dup(data), &validator)
          end
        end

        # @api private
        # @since 0.1.0
        def validator_accepts_kwargs?(validator)
          kw_kinds = %i[key keyreq keyrest]
          validator.parameters.any? { |kind, _| kw_kinds.include?(kind) }
        end

        # @api private
        # @since 0.1.0
        def symbolize_top_level_keys(hash)
          return {} unless hash.is_a?(Hash)

          hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = Values.deep_dup(v) }
        end

        # @api private
        # @since 0.1.0
        def with_fiber_scheduler(scheduler)
          unless Fiber.respond_to?(:set_scheduler)
            Logging.warn(@logger, "Fiber.set_scheduler unavailable on this Ruby runtime; skipping I/O guard")
            return yield
          end

          previous = Fiber.scheduler
          installed = install_fiber_scheduler(scheduler)
          yield
        ensure
          Fiber.set_scheduler(previous) if installed
        end

        # @api private
        # @since 0.1.0
        def install_fiber_scheduler(scheduler)
          Fiber.set_scheduler(scheduler)
          true
        rescue NotImplementedError, ArgumentError => exception
          Logging.warn(@logger, "Fiber.set_scheduler unsupported on this Ruby runtime; skipping I/O guard",
            error: exception.message)
          false
        end
      end
    end
  end
end
