# frozen_string_literal: true

require "dry/system"
require "mankai/jobs"

module Mankai
  module Workflows
    # Dry::System provider source that registers durable workflow components in a Hanami
    # application or slice.
    #
    #   # config/providers/workflows.rb
    #   require "mankai/workflows"
    #   require "mankai/workflows/sql"
    #
    #   Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
    #     configure do |config|
    #       config.workflows = {"onboarding" => "workflows.onboarding"}
    #     end
    #   end
    #
    # Then `include Deps["workflows"]` wherever you need the client.
    #
    # @api public
    # @since 0.1.0
    class ProviderSource < Dry::System::Provider::Source
      # Explicit allow-list mapping workflow type names (String) to container keys (String).
      #
      # @api public
      # @since 0.1.0
      setting :workflows, default: {}

      # Container namespace prefix under which activities must live.
      #
      # @api public
      # @since 0.1.0
      setting :activities_namespace, default: Registry::DEFAULT_ACTIVITIES_NAMESPACE

      # Default queue for workflow tasks, timers, watchdogs, and cleanup.
      #
      # @api public
      # @since 0.1.0
      setting :queue, default: DEFAULT_QUEUE

      # Default priority for workflow task jobs (lower runs earlier).
      #
      # @api public
      # @since 0.1.0
      setting :task_priority, default: DEFAULT_TASK_PRIORITY

      # Provider name prefix for the jobs provider (`"queue"` -> `"queue.backend"`, etc.).
      #
      # @api public
      # @since 0.1.0
      setting :queue_provider, default: "queue"

      # Optional custom store adapter implementing the {Store} contract.
      #
      # @api public
      # @since 0.1.0
      setting :store, default: nil

      # Table name prefix for `mankai-workflows-sql` when using the SQL jobs backend.
      #
      # @api public
      # @since 0.1.0
      setting :table_prefix, default: "workflow_"

      # Delimiter separating id prefixes (`run`, `wf`, `sig`) from ULIDs.
      #
      # @api public
      # @since 0.1.0
      setting :id_delimiter, default: IDs::DEFAULT_DELIMITER

      # Enable the thread-scoped TracePoint illegal-call guard. Defaults to `true` in Hanami
      # development and test environments, and `false` in production or outside Hanami.
      #
      # @api public
      # @since 0.1.0
      setting :guard_calls, default: nil

      # Retention period in seconds for closed runs (default: 30 days).
      #
      # @api public
      # @since 0.1.0
      setting :retention, default: Jobs::Cleanup::DEFAULT_RETENTION

      # History event count threshold that publishes `mankai.workflows.history.large`.
      #
      # @api public
      # @since 0.1.0
      setting :history_warn_events, default: Engine::Executor::DEFAULT_HISTORY_WARN_EVENTS

      # History event count threshold past which a run faults with `history_too_large`.
      #
      # @api public
      # @since 0.1.0
      setting :history_max_events, default: Engine::Executor::DEFAULT_HISTORY_MAX_EVENTS

      # Optional parent container when running in a slice sharing the app's jobs provider.
      #
      # @api public
      # @since 0.1.0
      setting :app_container, default: nil

      # Container keys of optional collaborators.
      #
      # @api public
      # @since 0.1.0
      setting :logger_key, default: "logger"

      # @api public
      # @since 0.1.0
      setting :notifications_key, default: "notifications"

      # Returns the current UTC time. Override in tests.
      #
      # @api public
      # @since 0.1.0
      setting :clock, default: -> { Time.now.utc }

      # Registers all `mankai.workflows.*` events on `notifications` up front when present,
      # without caching a null instrumenter if `notifications` registers later.
      #
      # @api private
      # @since 0.1.0
      def prepare
        instrumenter = build_instrumenter
        @instrumenter = instrumenter if instrumenter.notifications
      end

      # Validates configuration idempotently (0 threads, 0 DB queries, 0 extra pools) and
      # registers the client and library job components.
      #
      # @api private
      # @since 0.1.0
      def start
        reset_memoized!
        validate_scalar_settings!

        ids = IDs.new(delimiter: config.id_delimiter)
        registry = build_registry
        jobs_backend, jobs_enqueuer, jobs_registry = resolve_jobs_collaborators!
        verify_library_jobs!(jobs_registry)
        store = build_store!(jobs_backend)
        instrumenter = @instrumenter || build_instrumenter
        executor = build_executor(store: store, registry: registry, enqueuer: jobs_enqueuer, ids: ids,
          instrumenter: instrumenter)

        @store = store
        @executor = executor
        register_components(client: Client.new(executor: executor), store: store, registry: registry,
          executor: executor)
      end

      # Idempotent shutdown. Never stops or disconnects a shared `jobs_backend` or
      # `transaction_database`.
      #
      # @api private
      # @since 0.1.0
      def stop
        reset_memoized!
      end

      private

      # @api private
      # @since 0.1.0
      def reset_memoized!
        @store = nil
        @executor = nil
      end

      # @api private
      # @since 0.1.0
      def validate_scalar_settings!
        validate_non_empty_string!(config.queue, :queue)
        validate_non_empty_string!(config.queue_provider, :queue_provider)
        validate_task_priority!
        validate_history_limits!
        validate_retention!
        validate_guard_calls!
        validate_clock!
        validate_optional_key!(config.logger_key, :logger_key)
        validate_optional_key!(config.notifications_key, :notifications_key)
      end

      # @api private
      # @since 0.1.0
      def validate_task_priority!
        return if config.task_priority.is_a?(Integer)

        raise ConfigurationError, "config.task_priority must be an Integer, got #{config.task_priority.inspect}"
      end

      # @api private
      # @since 0.1.0
      def validate_history_limits!
        warn_limit = config.history_warn_events
        max_limit = config.history_max_events
        validate_positive_integer!(warn_limit, :history_warn_events)
        validate_positive_integer!(max_limit, :history_max_events)
        return if max_limit >= warn_limit

        raise ConfigurationError,
          "config.history_max_events (#{max_limit}) must be >= config.history_warn_events (#{warn_limit})"
      end

      # @api private
      # @since 0.1.0
      def validate_retention!
        value = config.retention
        return if (value.is_a?(Integer) || value.is_a?(Float)) && value.finite? && value.positive?

        raise ConfigurationError, "config.retention must be a finite positive number of seconds, got #{value.inspect}"
      end

      # @api private
      # @since 0.1.0
      def validate_guard_calls!
        value = config.guard_calls
        return if value.nil? || value.equal?(true) || value.equal?(false)

        raise ConfigurationError, "config.guard_calls must be true, false, or nil, got #{value.inspect}"
      end

      # @api private
      # @since 0.1.0
      def validate_clock!
        return if config.clock.respond_to?(:call)

        raise ConfigurationError, "config.clock must respond to #call, got #{config.clock.inspect}"
      end

      # @api private
      # @since 0.1.0
      def validate_optional_key!(value, name)
        return if value.nil?

        validate_non_empty_string!(value, name)
      end

      # @api private
      # @since 0.1.0
      def validate_non_empty_string!(value, name)
        return if value.is_a?(String) && !value.empty? && Values.utf8_compatible?(value)

        raise ConfigurationError, "config.#{name} must be a non-empty valid UTF-8 String, got #{value.inspect}"
      end

      # @api private
      # @since 0.1.0
      def validate_positive_integer!(value, name)
        return if value.is_a?(Integer) && value.positive?

        raise ConfigurationError, "config.#{name} must be a positive Integer, got #{value.inspect}"
      end

      # @api private
      # @since 0.1.0
      def build_instrumenter
        bus = resolve_optional(config.notifications_key)
        bus ? Instrumenter.new(bus) : Instrumenter::NULL
      end

      # @api private
      # @since 0.1.0
      def build_registry
        Registry.new(
          workflows: config.workflows,
          container: target,
          activities_namespace: config.activities_namespace,
          slice_prefix: detect_slice_prefix,
          slice_resolver: build_slice_resolver,
          validate_keys: true
        )
      end

      # @api private
      # @since 0.1.0
      def resolve_jobs_collaborators!
        prefix = config.queue_provider
        backend = resolve_jobs_component!("#{prefix}.backend")
        enqueuer = resolve_jobs_component!("#{prefix}.enqueuer")
        registry = resolve_jobs_component!("#{prefix}.registry")
        [backend, enqueuer, registry]
      end

      # @api private
      # @since 0.1.0
      def resolve_jobs_component!(key)
        return target[key] if target.key?(key)

        parent = parent_container
        return parent[key] if parent && !parent.equal?(target) && parent.key?(key)

        raise ConfigurationError,
          "Workflows provider could not find #{key.inspect}. Configure the mankai-jobs provider " \
          "(`#{config.queue_provider}`) before starting :workflows."
      end

      # Read-only check verifying `queue` provider's `library_jobs` maps every key in {LIBRARY_JOBS}
      # to its expected container key without resolving components from the target container.
      #
      # @api private
      # @since 0.1.0
      def verify_library_jobs!(jobs_registry)
        configured = configured_library_jobs
        missing = LIBRARY_JOBS.reject do |job_key, expected_target|
          library_job_mapped?(jobs_registry, configured, job_key, expected_target)
        end.keys
        return if missing.empty?

        raise ConfigurationError,
          "The jobs provider `#{config.queue_provider}` is missing workflow library jobs (#{missing.join(", ")}). " \
          "Add `config.library_jobs = config.library_jobs.merge(Mankai::Workflows::LIBRARY_JOBS)` " \
          "to config/providers/#{config.queue_provider}.rb."
      end

      # @api private
      # @since 0.1.0
      def configured_library_jobs
        provider_name = config.queue_provider.to_sym
        provider = find_provider(target, provider_name) || find_provider(parent_container, provider_name)
        return nil unless provider&.source.respond_to?(:config)

        source_config = provider.source.config
        source_config.respond_to?(:library_jobs) ? source_config.library_jobs : nil
      end

      # @api private
      # @since 0.1.0
      def find_provider(container, provider_name)
        return nil unless container.respond_to?(:providers)

        container.providers[provider_name]
      end

      # @api private
      # @since 0.1.0
      def library_job_mapped?(jobs_registry, configured, job_key, expected_target)
        return configured[job_key] == expected_target if configured.is_a?(Hash)
        return jobs_registry.mapped?(job_key) if jobs_registry.respond_to?(:mapped?)

        if defined?(Mankai::Jobs::Registry::Library) && jobs_registry.is_a?(Mankai::Jobs::Registry::Library)
          map = jobs_registry.instance_variable_get(:@map)
          return map.is_a?(Hash) && map[job_key] == expected_target
        end

        jobs_registry.key?(job_key)
      end

      # @api private
      # @since 0.1.0
      def build_store!(jobs_backend)
        return validate_custom_store!(config.store) unless config.store.nil?
        return Stores::Memory.new if jobs_backend.is_a?(Mankai::Jobs::Backends::Memory)
        return build_sql_store!(jobs_backend) if jobs_backend.respond_to?(:transaction_database)

        raise ConfigurationError,
          "Unsupported jobs backend #{jobs_backend.class} for mankai-workflows. " \
          "Durable timers require the SQL backend (mankai-jobs-sql) or the memory backend, " \
          "or an explicit custom adapter passed via `config.store`."
      end

      # @api private
      # @since 0.1.0
      def validate_custom_store!(store)
        missing = Store.missing_methods(store)
        return store if missing.empty?

        raise ConfigurationError,
          "Custom config.store #{store.class} does not implement required Store contract methods: " \
          "#{missing.join(", ")}"
      end

      # @api private
      # @since 0.1.0
      def build_sql_store!(jobs_backend)
        verify_sql_backend_modes!(jobs_backend)
        unless defined?(Mankai::Workflows::SQL::Store)
          raise ConfigurationError,
            "SQL jobs backend detected, but mankai-workflows-sql is not loaded. " \
            "Add `gem \"mankai-workflows-sql\"` and `require \"mankai/workflows/sql\"`."
        end

        Mankai::Workflows::SQL::Store.new(
          db: jobs_backend.transaction_database,
          table_prefix: config.table_prefix
        )
      end

      # @api private
      # @since 0.1.0
      def verify_sql_backend_modes!(jobs_backend)
        in_tx = jobs_backend.respond_to?(:in_transaction_mode) ? jobs_backend.in_transaction_mode : nil
        on_hung = jobs_backend.respond_to?(:on_hung_mode) ? jobs_backend.on_hung_mode : nil
        return if in_tx == :join && on_hung == :report

        raise ConfigurationError,
          "Workflow commits require the SQL jobs backend to use `in_transaction: :join` " \
          "(got #{in_tx.inspect}) and `on_hung: :report` (got #{on_hung.inspect})."
      end

      # @api private
      # @since 0.1.0
      def build_executor(store:, registry:, enqueuer:, ids:, instrumenter:)
        dispatcher = Engine::Dispatcher.new(
          enqueuer: enqueuer,
          default_queue: config.queue,
          task_priority: config.task_priority
        )
        Engine::Executor.new(
          store: store,
          registry: registry,
          dispatcher: dispatcher,
          ids: ids,
          instrumenter: instrumenter,
          logger: resolve_optional(config.logger_key),
          clock: config.clock,
          guard_calls: resolve_guard_calls,
          default_queue: config.queue,
          task_priority: config.task_priority,
          history_warn_events: config.history_warn_events,
          history_max_events: config.history_max_events
        )
      end

      # @api private
      # @since 0.1.0
      def register_components(client:, store:, registry:, executor:)
        register "workflows", client
        register "workflows.store", store
        register "workflows.registry", registry
        register "workflows.executor", executor
        register "workflows.jobs.workflow_task", Jobs::WorkflowTask.new(executor: executor)
        register "workflows.jobs.activity_task", Jobs::ActivityTask.new(executor: executor)
        register "workflows.jobs.timer_fired", Jobs::TimerFired.new(executor: executor)
        register "workflows.jobs.activity_watchdog", Jobs::ActivityWatchdog.new(executor: executor)
        register "workflows.jobs.cleanup", Jobs::Cleanup.new(
          store: store, retention: config.retention, clock: config.clock
        )
      end

      # @api private
      # @since 0.1.0
      def resolve_guard_calls
        return config.guard_calls unless config.guard_calls.nil?
        return false unless defined?(Hanami) && Hanami.respond_to?(:env?)

        Hanami.env?(:development, :test)
      end

      # @api private
      # @since 0.1.0
      def resolve_optional(key)
        return nil unless key
        return target[key] if target.key?(key)

        parent = parent_container
        parent && !parent.equal?(target) && parent.key?(key) ? parent[key] : nil
      end

      # @api private
      # @since 0.1.0
      def parent_container
        return config.app_container if config.app_container
        return Hanami.app if defined?(Hanami) && Hanami.respond_to?(:app?) && Hanami.app?

        nil
      end

      # @api private
      # @since 0.1.0
      def detect_slice_prefix
        return nil unless target.respond_to?(:slice_name)

        parent = parent_container
        return nil if parent && target.equal?(parent)

        target.slice_name&.to_s
      end

      # @api private
      # @since 0.1.0
      def build_slice_resolver
        parent = parent_container
        return nil unless parent.respond_to?(:slices)

        ->(slice_name) { resolve_slice_safely(parent, slice_name) }
      end

      # @api private
      # @since 0.1.0
      def resolve_slice_safely(parent, slice_name)
        parent.slices[slice_name.to_sym]
      rescue StandardError
        nil
      end
    end
  end
end
