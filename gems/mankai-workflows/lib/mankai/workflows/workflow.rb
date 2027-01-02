# frozen_string_literal: true

require "dry/configurable"
require "dry/monads"
require "dry/schema"

module Mankai
  module Workflows
    # Base class for durable workflows.
    #
    # Subclass `Mankai::Workflows::Workflow` (or your app's `App::Workflow` with
    # `# auto_register: false`), declare settings, schemas, signals, and queries, and implement
    # `#run` with keyword arguments matching the workflow input.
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

      # Schedules an activity and waits durably for its Result.
      #
      # @param key [String] container key of the activity (e.g. `"activities.charge"`)
      # @param queue [String, nil] optional queue override
      # @param retry_policy [RetryPolicy, Hash, nil] optional retry policy override
      # @param timeouts [Timeouts, Hash, nil] optional timeouts override
      # @param schedule_to_start_timeout [Numeric, nil] shorthand timeout override
      # @param start_to_close_timeout [Numeric, nil] shorthand timeout override
      # @param schedule_to_close_timeout [Numeric, nil] shorthand timeout override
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
        **input
      )
        merged_timeouts = merge_activity_timeouts(
          timeouts,
          schedule_to_start: schedule_to_start_timeout,
          start_to_close: start_to_close_timeout,
          schedule_to_close: schedule_to_close_timeout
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

      private

      # @api private
      # @since 0.1.0
      def current_context!
        Engine::Context.current!
      end

      # @api private
      # @since 0.1.0
      def merge_activity_timeouts(timeouts, schedule_to_start:, start_to_close:, schedule_to_close:)
        return timeouts if schedule_to_start.nil? && start_to_close.nil? && schedule_to_close.nil?

        base = timeouts.nil? ? {} : Timeouts.coerce(timeouts).to_h
        base["schedule_to_start"] = schedule_to_start unless schedule_to_start.nil?
        base["start_to_close"] = start_to_close unless start_to_close.nil?
        base["schedule_to_close"] = schedule_to_close unless schedule_to_close.nil?
        Timeouts.from_h(base)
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
