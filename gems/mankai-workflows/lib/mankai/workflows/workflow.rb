# frozen_string_literal: true

require "dry/configurable"
require "dry/monads"
require "dry/schema"

module Mankai
  module Workflows
    # Base class for durable workflows.
    #
    # Subclass `Mankai::Workflows::Workflow` (or your app's `App::Workflow` with
    # `# auto_register: false`), declare settings, schemas, signals, queries, and updates, and
    # implement `#run` with keyword arguments matching the workflow input.
    #
    # Execution context is stored in Fiber-local storage and each workflow task runs on a duped
    # instance, so memoized Hanami container components stay thread-safe across concurrent runs.
    #
    # @api public
    # @since 0.1.0
    class Workflow
      extend Dry::Configurable
      include Dry::Monads[:result]

      setting :queue
      setting :execution_timeout
      setting :task_priority
      setting :input_schema
      setting :signals, default: {}.freeze
      setting :queries, default: {}.freeze
      setting :updates, default: {}.freeze

      # Immutable definition of a declared workflow update handler.
      #
      # @api private
      # @since 0.1.0
      UpdateDefinition = Data.define(:name, :schema, :validator, :handler)

      # DSL builder used by `Workflow.update(:name) { ... }`.
      #
      # @api public
      # @since 0.1.0
      class UpdateBuilder < BasicObject
        # @api private
        # @since 0.1.0
        attr_reader :schema_obj, :validator_proc, :handler_proc

        # @api private
        # @since 0.1.0
        def initialize
          @schema_obj = nil
          @validator_proc = nil
          @handler_proc = nil
          @configured = false
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def configured?
          @configured
        end

        # Declares the `dry-schema` JSON schema for update input data.
        #
        # @return [Dry::Schema::JSON]
        #
        # @api public
        # @since 0.1.0
        def schema(&block)
          ::Kernel.raise ::ArgumentError, "update schema requires a block" unless block

          @configured = true
          @schema_obj = ::Dry::Schema.JSON(&block)
        end

        # Declares an optional read-only validator block invoked before accepting an update.
        #
        # @return [Proc]
        #
        # @api public
        # @since 0.1.0
        def validate(&block)
          ::Kernel.raise ::ArgumentError, "update validate requires a block" unless block

          @configured = true
          @validator_proc = block
        end

        # Declares the update handler block (may use every workflow API).
        #
        # @return [Proc]
        #
        # @api public
        # @since 0.1.0
        def handle(&block)
          ::Kernel.raise ::ArgumentError, "update handle requires a block" unless block

          @configured = true
          @handler_proc = block
        end
      end

      # Class-level declarative DSL for workflow definitions.
      #
      # @api public
      # @since 0.1.0
      module ClassMethods
        # Declares or returns the `dry-schema` JSON schema for validating workflow input.
        #
        # @return [Dry::Schema::JSON, nil]
        #
        # @api public
        # @since 0.1.0
        def input_schema(&block)
          config.input_schema = Dry::Schema.JSON(&block) if block
          config.input_schema
        end

        # Declares a named signal accepted by this workflow, optionally with a `dry-schema` JSON
        # schema for its data payload.
        #
        # @param name [Symbol, String]
        # @return [Dry::Schema::JSON, nil]
        #
        # @api public
        # @since 0.1.0
        def signal(name, &block)
          sym = normalize_declaration_name!(name, :signal)
          schema = block ? Dry::Schema.JSON(&block) : nil
          config.signals = config.signals.merge(sym => schema).freeze
          schema
        end

        # Declares a read-only query handler for this workflow.
        #
        # @param name [Symbol, String]
        # @return [Proc]
        #
        # @api public
        # @since 0.1.0
        def query(name, &block)
          sym = normalize_declaration_name!(name, :query)
          raise ArgumentError, "query #{sym.inspect} requires a block" unless block

          config.queries = config.queries.merge(sym => block).freeze
          block
        end

        # Declares a synchronous validated update on this workflow.
        #
        # Supports either a DSL block (`schema { ... }`, optional `validate { ... }`, `handle { ... }`)
        # or inline `schema:` / `validate:` options with the handler block.
        #
        # @param name [Symbol, String]
        # @param schema [Dry::Schema::Processor, nil]
        # @param validate [Proc, nil]
        # @return [UpdateDefinition]
        #
        # @api public
        # @since 0.1.0
        def update(name, schema: nil, validate: nil, &block)
          sym = normalize_declaration_name!(name, :update)
          raise ArgumentError, "update #{sym.inspect} requires a block" unless block

          defn = build_update_definition(sym, schema: schema, validate: validate, block: block)
          config.updates = config.updates.merge(sym => defn).freeze
          defn
        end

        # @api private
        # @since 0.1.0
        def build_update_definition(sym, schema:, validate:, block:)
          unless schema.nil? && validate.nil? && block.arity.zero?
            return UpdateDefinition.new(name: sym, schema: schema, validator: validate, handler: block)
          end

          evaluate_zero_arg_update_block(sym, block)
        end
        private :build_update_definition

        # @api private
        # @since 0.1.0
        def evaluate_zero_arg_update_block(sym, block)
          builder = UpdateBuilder.new
          begin
            builder.instance_exec(&block)
          rescue NoMethodError
            raise if builder.configured?

            return UpdateDefinition.new(name: sym, schema: nil, validator: nil, handler: block)
          end

          return UpdateDefinition.new(name: sym, schema: nil, validator: nil, handler: block) unless builder.configured?
          unless builder.handler_proc
            raise ArgumentError, "update #{sym.inspect} DSL block requires a `handle { ... }` block"
          end

          UpdateDefinition.new(
            name: sym, schema: builder.schema_obj, validator: builder.validator_proc, handler: builder.handler_proc
          )
        end
        private :evaluate_zero_arg_update_block

        # @param name [Symbol, String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def declared_signal?(name)
          sym = coerce_name(name)
          !sym.nil? && config.signals.key?(sym)
        end

        # @param name [Symbol, String]
        # @return [Dry::Schema::JSON, nil]
        #
        # @api public
        # @since 0.1.0
        def signal_schema(name)
          sym = coerce_name(name)
          sym ? config.signals[sym] : nil
        end

        # @param name [Symbol, String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def declared_query?(name)
          sym = coerce_name(name)
          !sym.nil? && config.queries.key?(sym)
        end

        # @param name [Symbol, String]
        # @return [Proc, nil]
        #
        # @api public
        # @since 0.1.0
        def query_handler(name)
          sym = coerce_name(name)
          sym ? config.queries[sym] : nil
        end

        # @param name [Symbol, String]
        # @return [Boolean]
        #
        # @api public
        # @since 0.1.0
        def declared_update?(name)
          sym = coerce_name(name)
          !sym.nil? && config.updates.key?(sym)
        end

        # @param name [Symbol, String]
        # @return [UpdateDefinition, nil]
        #
        # @api public
        # @since 0.1.0
        def update_definition(name)
          sym = coerce_name(name)
          sym ? config.updates[sym] : nil
        end

        # Validates and normalizes workflow input against JSON safety and any declared
        # `input_schema`.
        #
        # @param input [Object]
        # @return [Dry::Monads::Result] Success(normalized_hash) or Failure[:invalid_input, errors]
        #
        # @api public
        # @since 0.1.0
        def validate_input(input)
          validate_hash_with_schema(input, config.input_schema, error_code: :invalid_input, label: "input")
        end

        # Validates and normalizes signal data against signal declaration, JSON safety, and any
        # declared signal schema.
        #
        # @param name [Symbol, String]
        # @param data [Object]
        # @return [Dry::Monads::Result] Success(normalized_data), Failure(:unknown_signal), or
        #   Failure[:invalid_data, errors]
        #
        # @api public
        # @since 0.1.0
        def validate_signal_data(name, data)
          return Dry::Monads::Failure(:unknown_signal) unless declared_signal?(name)

          schema = signal_schema(name)
          return validate_hash_with_schema(data, schema, error_code: :invalid_data, label: "signal") if schema

          normalize_value(data, error_code: :invalid_data, label: "signal")
        end

        # Validates and normalizes update data against declared update handlers, JSON safety, and
        # any declared `dry-schema` (checking key presence via `hash.key?`).
        #
        # @param name [Symbol, String]
        # @param data [Object]
        # @return [Dry::Monads::Result] Success(normalized_data), Failure(:unknown_update), or
        #   Failure[:invalid_input, errors]
        #
        # @api public
        # @since 0.1.0
        def validate_update_data(name, data)
          defn = update_definition(name)
          return Dry::Monads::Failure(:unknown_update) unless defn
          if defn.schema
            return validate_hash_with_schema(data, defn.schema, error_code: :invalid_input,
              label: "update")
          end

          normalize_value(data, error_code: :invalid_input, label: "update")
        end

        private

        # @api private
        # @since 0.1.0
        def validate_hash_with_schema(value, schema, error_code:, label:)
          return Dry::Monads::Failure[error_code, {base: ["must be a Hash"]}] unless value.is_a?(Hash)

          normalized_result = normalize_value(value, error_code: error_code, label: label)
          return normalized_result if normalized_result.failure?
          return normalized_result unless schema

          schema_result = schema.call(normalized_result.value!)
          return Dry::Monads::Failure[error_code, schema_result.errors.to_h] if schema_result.failure?

          normalize_value(schema_result.to_h, error_code: error_code, label: label)
        end

        # @api private
        # @since 0.1.0
        def normalize_value(value, error_code:, label:)
          result = Values.validate_and_normalize(value, label: label)
          return Dry::Monads::Failure[error_code, {base: [result.failure.detail]}] if result.failure?

          Dry::Monads::Success(result.value!)
        end

        # @api private
        # @since 0.1.0
        def normalize_declaration_name!(name, kind)
          sym = coerce_name(name)
          return sym if sym

          raise ArgumentError, "#{kind} name must be a non-empty Symbol or String, got #{name.inspect}"
        end

        # @api private
        # @since 0.1.0
        def coerce_name(name)
          case name
          when Symbol
            name.name.empty? ? nil : name
          when String
            name.empty? || !Values.utf8_compatible?(name) ? nil : name.to_sym
          end
        end
      end

      extend ClassMethods

      # Entrypoint implemented by workflow subclasses.
      #
      # @api public
      # @since 0.1.0
      def run(**)
        raise NotImplementedError, "#{self.class} must implement #run"
      end

      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def workflow_id
        current_context!.workflow_id
      end

      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def run_id
        current_context!.run_id
      end

      # Returns immutable metadata about the currently executing run (including
      # `continue_as_new_suggested`, `memo`, and `search_attributes`).
      #
      # @return [WorkflowInfo]
      #
      # @api public
      # @since 0.1.0
      def info
        current_context!.info
      end

      # Schedules an activity and waits durably for its Result.
      #
      # @param key [String] container key of the activity (e.g. `"activities.charge"`)
      # @param queue [String, nil] optional queue override
      # @param retry_policy [RetryPolicy, Hash, nil] optional retry policy override
      # @param timeouts [Timeouts, Hash, nil] optional timeouts override
      # @param schedule_to_start_timeout [Numeric, nil] shorthand timeout override
      # @param start_to_close_timeout [Numeric, nil] shorthand timeout override
      # @param schedule_to_close_timeout [Numeric, nil] shorthand timeout override
      # @param heartbeat_timeout [Numeric, nil] shorthand heartbeat timeout override
      # @param input [Hash] keyword arguments passed to the activity
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def activity(
        key,
        queue: nil,
        retry_policy: nil,
        timeouts: nil,
        schedule_to_start_timeout: nil,
        start_to_close_timeout: nil,
        schedule_to_close_timeout: nil,
        heartbeat_timeout: nil,
        **input
      )
        merged_timeouts = merge_activity_timeouts(
          timeouts,
          schedule_to_start: schedule_to_start_timeout,
          start_to_close: start_to_close_timeout,
          schedule_to_close: schedule_to_close_timeout,
          heartbeat: heartbeat_timeout
        )
        current_context!.activity(
          key,
          input: input,
          queue: queue,
          retry_policy: retry_policy,
          timeouts: merged_timeouts
        )
      end

      # Schedules an activity and returns the unwrapped Success value, raising
      # {ActivityFailedError} on Failure.
      #
      # @param key [String]
      # @param options [Hash]
      # @return [Object]
      # @raise [Mankai::Workflows::ActivityFailedError]
      #
      # @api public
      # @since 0.1.0
      def activity!(key, **options)
        result = activity(key, **options)
        return result.value! if result.success?

        failure = result.failure
        problem = extract_activity_problem(key, failure)
        raise ActivityFailedError.new(problem.detail || problem.title, problem: problem)
      end

      # Executes a short activity directly inside the current workflow task (outside workflow
      # guards), recording its result in history. Keep local activities brief because the
      # `workflow_open_runs` row lock is held until the workflow task commits.
      #
      # @param key [String]
      # @param retry_policy [RetryPolicy, Hash, nil]
      # @param timeout [Numeric] cooperative monotonic budget in seconds (default 10s)
      # @param input [Hash]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def local_activity(key, retry_policy: nil, timeout: Engine::Context::DEFAULT_LOCAL_ACTIVITY_TIMEOUT, **input)
        current_context!.local_activity(key, input: input, retry_policy: retry_policy, timeout: timeout)
      end

      # Executes a local activity and unwraps Success or raises {ActivityFailedError}.
      #
      # @param key [String]
      # @param options [Hash]
      # @return [Object]
      # @raise [Mankai::Workflows::ActivityFailedError]
      #
      # @api public
      # @since 0.1.0
      def local_activity!(key, **options)
        result = local_activity(key, **options)
        return result.value! if result.success?

        problem = extract_activity_problem(key, result.failure)
        raise ActivityFailedError.new(problem.detail || problem.title, problem: problem)
      end

      # Starts a block of workflow code concurrently as a deterministic {Future}.
      #
      # @return [Future]
      #
      # @api public
      # @since 0.1.0
      def async(&block)
        current_context!.async(&block)
      end

      # Waits for all given futures to finish and returns their results in declared order.
      #
      # @param futures [Array<Future>]
      # @return [Array<Object>]
      #
      # @api public
      # @since 0.1.0
      def wait_all(*futures)
        current_context!.wait_all(futures.flatten(1))
      end

      # Waits for the first future to finish and returns `[future, result]`.
      #
      # @param futures [Array<Future>]
      # @param cancel_rest [Boolean]
      # @return [Array(Future, Object)]
      #
      # @api public
      # @since 0.1.0
      def wait_any(*futures, cancel_rest: false)
        current_context!.wait_any(futures.flatten(1), cancel_rest: cancel_rest)
      end

      # Opens a child {CancellationScope} covering everything started inside the block.
      #
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      def cancellation_scope(&block)
        current_context!.cancellation_scope(&block)
      end

      # Time-limits a block of workflow code to `seconds`, cancelling pending work and raising
      # {TimeoutError} (type `timeout`, status 408) if exceeded.
      #
      # @param seconds [Numeric]
      # @return [Object]
      # @raise [Mankai::Workflows::TimeoutError]
      #
      # @api public
      # @since 0.1.0
      def with_timeout(seconds, &block)
        current_context!.with_timeout(seconds, &block)
      end

      # Retries a block of workflow code under `policy` using durable sleeps and deterministic jitter.
      #
      # @param policy [RetryPolicy, Hash]
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      def retrying(policy, &block)
        current_context!.retrying(policy, &block)
      end

      # Starts a registered workflow as a child in the parent's task commit.
      #
      # @param type [String]
      # @param id [String, nil] optional workflow id (defaults to deterministic `wf_` ULID)
      # @param parent_close [Symbol, String] `:terminate`, `:request_cancel`, or `:abandon`
      # @param queue [String, nil]
      # @param execution_timeout [Numeric, nil]
      # @param input [Hash, nil]
      # @param kwargs [Hash]
      # @return [ChildHandle]
      #
      # @api public
      # @since 0.1.0
      def start_child(type, id: nil, parent_close: :terminate, queue: nil, execution_timeout: nil, input: nil, **kwargs)
        payload = if input.nil?
                    kwargs
                  else
                    (kwargs.empty? ? input : input.merge(kwargs))
                  end
        current_context!.start_child(
          type,
          input: payload,
          id: id,
          parent_close: parent_close,
          queue: queue,
          execution_timeout: execution_timeout
        )
      end

      # Starts a child workflow and awaits its Result (`Success(result)` or
      # `Failure[:child_faulted, problem]` / `Failure[:child_cancelled, reason]`).
      #
      # @param type [String]
      # @param options [Hash]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def child(type, **options)
        start_child(type, **options).result
      end

      # Durably sleeps for `seconds` without holding a worker thread.
      #
      # @param seconds [Numeric]
      # @return [nil]
      #
      # @api public
      # @since 0.1.0
      def sleep(seconds)
        current_context!.sleep(seconds)
      end

      # Waits for the oldest unconsumed signal matching `name`, or returns `nil` when `timeout`
      # expires.
      #
      # @param name [Symbol, String]
      # @param timeout [Numeric, nil]
      # @return [Signal, nil]
      #
      # @api public
      # @since 0.1.0
      def wait_for(name, timeout: nil)
        current_context!.wait_for(name, timeout: timeout)
      end

      # Waits for the first unconsumed signal matching any of `names`, or returns `nil` when
      # `timeout` expires.
      #
      # @param names [Array<Symbol, String>]
      # @param timeout [Numeric, nil]
      # @return [Signal, nil]
      #
      # @api public
      # @since 0.1.0
      def wait_for_any(*names, timeout: nil)
        current_context!.wait_for_any(*names, timeout: timeout)
      end

      # Marks a new code path safely for in-flight runs; returns `true` for runs reaching it for
      # the first time and `false` for runs whose history passed this point before the patch.
      #
      # @param name [Symbol, String]
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def patched?(name)
        current_context!.patched?(name)
      end

      # Accepts an existing historical patch marker without branching on it so old paths can be
      # deleted after old runs close.
      #
      # @param name [Symbol, String]
      # @return [nil]
      #
      # @api public
      # @since 0.1.0
      def deprecate_patch(name)
        current_context!.deprecate_patch(name)
      end

      # Closes this run as `continued_as_new` and atomically starts a fresh run with the same
      # workflow id, new `input`, and carried-over unconsumed signals.
      #
      # @param input [Hash, nil]
      # @param kwargs [Hash]
      # @return [void]
      #
      # @api public
      # @since 0.1.0
      def continue_as_new(input = nil, **kwargs)
        payload = if input.nil?
                    kwargs
                  else
                    (kwargs.empty? ? input : input.merge(kwargs))
                  end
        current_context!.continue_as_new(payload)
      end

      # Builds a new {Saga} compensation helper bound to this workflow.
      #
      # @return [Saga]
      #
      # @api public
      # @since 0.1.0
      def saga
        Saga.new(self)
      end

      # Publishes a custom notification on `mankai.workflows.custom` after the task commits
      # (and never again on replay). Do not include secrets in `payload`.
      #
      # @param name [Symbol, String]
      # @param payload [Hash]
      # @return [nil]
      #
      # @api public
      # @since 0.1.0
      def notify(name, payload = {})
        current_context!.notify(name, payload)
      end

      # Upserts declared search attributes on the current workflow run.
      #
      # @param attrs [Hash]
      # @return [Hash]
      #
      # @api public
      # @since 0.1.0
      def upsert_search_attributes(**attrs)
        current_context!.upsert_search_attributes(attrs)
      end

      # Returns the deterministic UTC timestamp for the current workflow task.
      #
      # @return [Time]
      #
      # @api public
      # @since 0.1.0
      def now
        current_context!.now
      end

      # Returns the deterministic `Random` stream for the current run.
      #
      # @return [Random]
      #
      # @api public
      # @since 0.1.0
      def random
        current_context!.random
      end

      # Generates a deterministic UUID v4 string.
      #
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def uuid
        current_context!.uuid
      end

      # Generates a deterministic lowercase ULID timed by {#now}.
      #
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def ulid
        current_context!.ulid
      end

      # Runs the block once, records its JSON-round-tripped result in history, and returns the
      # recorded value on replay.
      #
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      def side_effect(&block)
        current_context!.side_effect(&block)
      end

      # Executes the block shielded from cancellation delivery so cleanup activities can complete.
      #
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      def shielded(&block)
        current_context!.shielded(&block)
      end

      # Explicitly faults the workflow run with a custom CNCF problem record.
      #
      # @param type [String]
      # @param status [Integer]
      # @param title [String, nil]
      # @param detail [String, nil]
      # @param instance [String, nil]
      # @param details [Hash, nil]
      # @return [void]
      #
      # @api public
      # @since 0.1.0
      def fail_workflow(type, status: 500, title: nil, detail: nil, instance: nil, details: nil)
        current_context!.fail_workflow(
          type: type,
          status: status,
          title: title,
          detail: detail,
          instance: instance,
          details: details
        )
      end

      # Rejects an incoming update from inside an `update` `validate` block without recording
      # anything in workflow history.
      #
      # @param reason [String]
      # @raise [Mankai::Workflows::Error]
      #
      # @api public
      # @since 0.1.0
      def reject!(reason)
        raise Error, reason.to_s
      end

      private

      # @api private
      # @since 0.1.0
      def current_context!
        Engine::Context.current!
      end

      # @api private
      # @since 0.1.0
      def merge_activity_timeouts(timeouts, schedule_to_start:, start_to_close:, schedule_to_close:, heartbeat:)
        overrides = {
          "schedule_to_start" => schedule_to_start,
          "start_to_close" => start_to_close,
          "schedule_to_close" => schedule_to_close,
          "heartbeat" => heartbeat
        }.compact
        return timeouts if overrides.empty?

        base = timeouts.nil? ? {} : Timeouts.coerce(timeouts).to_h
        Timeouts.from_h(base.merge(overrides))
      end

      # @api private
      # @since 0.1.0
      def extract_activity_problem(key, failure)
        if failure.is_a?(Array) && failure.first == :activity_failed && failure[1].is_a?(Problem)
          return failure[1]
        end
        return failure if failure.is_a?(Problem)

        normalized_failure = Values.validate_and_normalize(failure).value_or(failure.inspect)
        Problem.activity(
          title: "Activity #{key} failed",
          detail: "Activity #{key} returned Failure(#{failure.inspect})",
          details: {"activity" => key.to_s, "failure" => normalized_failure}
        )
      end
    end
  end
end
