# frozen_string_literal: true

require "logger"
require "dry/system"

module Mankai
  module Jobs
    # dry-system provider source that wires mankai-jobs into a container.
    #
    # In a Hanami app:
    #
    #   # config/providers/queue.rb
    #   require "mankai/jobs"
    #   require "mankai/jobs/sql"
    #
    #   Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
    #     configure do |config|
    #       config.backend = Hanami.env?(:test) ? :memory : Mankai::Jobs::SQL.backend(workers: [{queues: ["*"]}])
    #     end
    #   end
    #
    # Registers (with namespace: true and provider name :queue):
    #   "queue.enqueuer"  Enqueuer      inject this to enqueue jobs
    #   "queue.backend"   the backend   for admin tasks and `hanami jobs start`
    #   "queue.runner"    Runner
    #   "queue.builder"   EnvelopeBuilder
    #   "queue.registry"  the job registry
    #
    # Jobs live under the `jobs_namespace` ("jobs" by default, i.e. app/jobs/). Keep the
    # provider's name different from that namespace, so framework components can never be
    # mistaken for jobs.
    #
    # In a slice, register the same provider in the slice's config/providers/. Its enqueuer then
    # stores keys like "admin:jobs.import", which every Runner can resolve. Slices usually share
    # the app's backend: `config.backend = Hanami.app["queue.backend"]`.
    #
    # @api public
    # @since 0.1.0
    class ProviderSource < Dry::System::Provider::Source
      # @api private
      # @since 0.1.0
      BUILT_IN_BACKENDS = {
        memory: -> { Backends::Memory.factory },
        inline: ->(**options) { Backends::Inline.factory(**options) },
        async: ->(**options) { Backends::Async.factory(**options) }
      }.freeze

      # :memory, :inline or :async; a factory (responds to call(context)); or a backend object.
      #
      # @api public
      # @since 0.1.0
      setting :backend, default: :memory

      # Keyword options for a built-in backend, e.g. {threads: 5} for :async.
      #
      # @api public
      # @since 0.1.0
      setting :backend_options, default: {}

      # Container namespace that jobs are resolved from.
      #
      # @api public
      # @since 0.1.0
      setting :jobs_namespace, default: "jobs"

      # Perform middleware: objects with `call(envelope, job) { ... }`, outermost first.
      #
      # @api public
      # @since 0.1.0
      setting :middleware, default: []

      # Enqueue middleware: objects with `call(envelope)` returning an Envelope or a Failure.
      #
      # @api public
      # @since 0.1.0
      setting :enqueue_middleware, default: []

      # Log the start and end of each job.
      #
      # @api public
      # @since 0.1.0
      setting :log_jobs, default: true

      # Retry policy object (see RetryPolicy). nil uses RetryPolicy.new.
      #
      # @api public
      # @since 0.1.0
      setting :retry_policy, default: nil

      # Called with (error, context) when a job fails for good, or a rule with report: true matches.
      #
      # @api public
      # @since 0.1.0
      setting :error_reporter, default: nil

      # Opt-in argument serializers, e.g. Mankai::Jobs::Serializers::ALL.
      #
      # @api public
      # @since 0.1.0
      setting :serializers, default: []

      # Prepended to every queue name ("staging" makes "default" into "staging_default").
      #
      # @api public
      # @since 0.1.0
      setting :queue_prefix, default: nil

      # Capture the locale (from the "i18n" component) at enqueue and restore it in the job.
      #
      # @api public
      # @since 0.1.0
      setting :capture_locale, default: false

      # Recurring task definitions (see Recurring.build).
      #
      # @api public
      # @since 0.1.0
      setting :recurring, default: {}

      # Job registry. nil picks one: across the Hanami app and its slices, or this container.
      #
      # @api public
      # @since 0.1.0
      setting :registry, default: nil

      # Maps reserved `mankai.*` job keys to container keys for jobs shipped by other gems.
      #
      # @api public
      # @since 0.3.0
      setting :library_jobs, default: {}

      # Generates job ids. Must respond to `#call` and return a non-empty String of at most 36 bytes.
      #
      # @api public
      # @since 0.3.0
      setting :id_generator, default: EnvelopeBuilder::DEFAULT_ID_GENERATOR

      # Container keys of collaborators, used when present.
      #
      # @api public
      # @since 0.1.0
      setting :logger_key, default: "logger"
      # @api public
      # @since 0.1.0
      setting :notifications_key, default: "notifications"
      # @api public
      # @since 0.1.0
      setting :i18n_key, default: "i18n"

      # Returns the current UTC time. Override in tests.
      #
      # @api public
      # @since 0.1.0
      setting :clock, default: -> { Time.now.utc }

      # Registers notification events before `start` so subscribers can attach during boot.
      #
      # @api private
      # @since 0.2.0
      def prepare
        bus = component(config.notifications_key)
        @jobs_instrumenter = Instrumenter.new(bus) if bus
      end

      # @api private
      # @since 0.1.0
      def start
        reset_memoized_collaborators
        validate_config!
        builder = build_builder
        perform_middleware, enqueue_middleware = build_middleware
        runner = build_runner(perform_middleware)
        backend = build_backend(build_context(builder, runner))
        enqueuer = Enqueuer.new(
          builder: builder, backend: backend, middleware: enqueue_middleware, instrumenter: jobs_instrumenter,
          error_reporter: config.error_reporter, logger: jobs_logger
        )

        register "registry", jobs_registry
        register "builder", builder
        register "runner", runner
        register "backend", backend
        register "enqueuer", enqueuer
        @backend = backend
        @owns_backend = !config.backend.respond_to?(:push)
      end

      # @api private
      # @since 0.1.0
      def stop
        backend = @backend
        owns = @owns_backend
        @backend = nil
        @owns_backend = false
        backend.close if owns && backend.respond_to?(:close)
      end

      private

      # Clears memoized collaborators so retrying #start after a failure or late registration
      # rebuilds fresh objects from the current container state.
      #
      # @api private
      # @since 0.3.0
      def reset_memoized_collaborators
        @jobs_logger = nil
        @jobs_instrumenter = nil
        @jobs_serializer = nil
        @jobs_registry = nil
      end

      # Validates provider settings before registering components or memoizing ivars.
      #
      # @api private
      # @since 0.3.0
      def validate_config!
        validate_id_generator!
        validate_jobs_namespace!
        validate_collections!
        validate_flags_and_prefix!
        validate_collaborators!
        Registry::Library.normalize_map!(config.library_jobs)
      end

      # @api private
      # @since 0.3.0
      def validate_id_generator!
        return if config.id_generator.respond_to?(:call)

        raise ConfigurationError,
          "id_generator must respond to #call (for example, -> { SecureRandom.uuid }), " \
          "got #{config.id_generator.inspect}"
      end

      # @api private
      # @since 0.3.0
      def validate_jobs_namespace!
        namespace = config.jobs_namespace
        unless namespace.is_a?(String) && Registry.valid_key?(namespace) &&
               !namespace.strip.empty? && !namespace.split(".").empty?
          raise ConfigurationError,
            "jobs_namespace must be a non-empty valid UTF-8 String, got #{namespace.inspect}"
        end
        return unless namespace == "mankai" || namespace.start_with?(Registry::Library::PREFIX)

        raise ConfigurationError,
          "jobs_namespace #{namespace.inspect} conflicts with the reserved #{Registry::Library::PREFIX.inspect} " \
          'library job namespace; choose another namespace such as "jobs"'
      end

      # @api private
      # @since 0.3.0
      def validate_collections!
        assert_type!(config.backend_options, Hash, :backend_options)
        validate_middleware_list!(config.middleware, :middleware)
        validate_middleware_list!(config.enqueue_middleware, :enqueue_middleware)
        validate_serializers!
      end

      # @api private
      # @since 0.3.0
      def validate_middleware_list!(list, name)
        assert_type!(list, Array, name)
        return if list.all? { |entry| entry.respond_to?(:call) }

        raise ConfigurationError, "#{name} entries must respond to #call"
      end

      # @api private
      # @since 0.3.0
      def validate_serializers!
        assert_type!(config.serializers, Array, :serializers)
        required = %i[key match? dump load]
        return if config.serializers.all? { |entry| required.all? { |method_name| entry.respond_to?(method_name) } }

        raise ConfigurationError, "serializers entries must respond to :key, :match?, :dump, and :load"
      end

      # @api private
      # @since 0.3.0
      def assert_type!(value, klass, name)
        return if value.is_a?(klass)

        raise ConfigurationError, "#{name} must be a #{klass}, got #{value.class}"
      end

      # @api private
      # @since 0.3.0
      def validate_flags_and_prefix!
        unless [true, false].include?(config.log_jobs)
          raise ConfigurationError, "log_jobs must be true or false, got #{config.log_jobs.inspect}"
        end
        unless [true, false].include?(config.capture_locale)
          raise ConfigurationError, "capture_locale must be true or false, got #{config.capture_locale.inspect}"
        end

        prefix = config.queue_prefix
        return if prefix.nil? || (prefix.is_a?(String) && Registry.valid_key?(prefix) && !prefix.strip.empty?)

        raise ConfigurationError, "queue_prefix must be nil or a non-empty valid UTF-8 String, got #{prefix.inspect}"
      end

      # @api private
      # @since 0.3.0
      def validate_collaborators!
        assert_callable!(config.clock, :clock, allow_nil: false)
        assert_callable!(config.retry_policy, :retry_policy, allow_nil: true)
        assert_callable!(config.error_reporter, :error_reporter, allow_nil: true)
        validate_registry!
        %i[logger_key notifications_key i18n_key].each do |name|
          validate_container_key!(config.public_send(name), name)
        end
      end

      # @api private
      # @since 0.3.0
      def validate_registry!
        registry = config.registry
        return if registry.nil? || (registry.respond_to?(:fetch) && registry.respond_to?(:key?))

        raise ConfigurationError, "registry must be nil or respond to #fetch and #key?, got #{registry.inspect}"
      end

      # @api private
      # @since 0.3.0
      def assert_callable!(value, name, allow_nil:)
        return if (allow_nil && value.nil?) || value.respond_to?(:call)

        expected = allow_nil ? "nil or respond to #call" : "respond to #call"
        raise ConfigurationError, "#{name} must #{expected}, got #{value.inspect}"
      end

      # @api private
      # @since 0.3.0
      def validate_container_key!(key, name)
        return if key.nil?
        if (key.is_a?(String) || key.is_a?(Symbol)) && Registry.valid_key?(key.to_s) &&
           !key.to_s.strip.empty? && !key.to_s.split(".").empty?
          return
        end

        raise ConfigurationError, "#{name} must be nil or a valid container key, got #{key.inspect}"
      end

      # @api private
      # @since 0.1.0
      def component(key)
        return nil unless key && (key.is_a?(String) || key.is_a?(Symbol))

        text = key.to_s
        return nil unless Registry.valid_key?(text) && !text.strip.empty? && !text.split(".").empty?

        target.key?(key) ? target[key] : nil
      end

      # @api private
      # @since 0.1.0
      def jobs_logger
        @jobs_logger ||= component(config.logger_key) || Logger.new($stdout)
      end

      # @api private
      # @since 0.1.0
      def jobs_instrumenter
        @jobs_instrumenter ||= Instrumenter.new(component(config.notifications_key))
      end

      # @api private
      # @since 0.1.0
      def jobs_serializer
        @jobs_serializer ||= Serializer.new(config.serializers)
      rescue SerializationError => exception
        raise ConfigurationError, "invalid serializers: #{exception.message}"
      end

      # @api private
      # @since 0.1.0
      def jobs_registry
        @jobs_registry ||= build_library_registry(hanami_slice)
      end

      # @api private
      # @since 0.1.0
      def build_builder
        slice = hanami_slice
        EnvelopeBuilder.new(
          registry: jobs_registry, clock: config.clock, id_generator: config.id_generator,
          serializer: jobs_serializer,
          key_prefix: slice && !slice.app? ? "#{slice.slice_name}:" : nil,
          queue_prefix: config.queue_prefix
        )
      end

      # @return [Array(Array, Array)] perform middleware and enqueue middleware, outermost first
      #
      # @api private
      # @since 0.1.0
      def build_middleware
        perform = config.middleware.dup
        enqueue = config.enqueue_middleware.dup
        if config.capture_locale
          i18n = component(config.i18n_key)
          unless i18n
            raise ConfigurationError,
              "capture_locale requires #{config.i18n_key.inspect} to be registered in the container"
          end

          locale = Middleware::Locale.new(i18n: i18n)
          perform.unshift(locale)
          enqueue.unshift(locale)
        end
        perform.unshift(Middleware::Logging.new(logger: jobs_logger)) if config.log_jobs
        [perform, enqueue]
      end

      # @api private
      # @since 0.1.0
      def build_runner(middleware)
        Runner.new(
          registry: jobs_registry,
          retry_policy: config.retry_policy || RetryPolicy.new(clock: config.clock),
          middleware: middleware,
          serializer: jobs_serializer,
          instrumenter: jobs_instrumenter,
          error_reporter: config.error_reporter,
          logger: jobs_logger,
          clock: config.clock
        )
      end

      # @api private
      # @since 0.1.0
      def build_context(builder, runner)
        Context.new(
          container: target, builder: builder, runner: runner, recurring: Recurring.build(config.recurring),
          clock: config.clock, logger: jobs_logger, instrumenter: jobs_instrumenter
        )
      end

      # @api private
      # @since 0.1.0
      def build_backend(context)
        backend = config.backend
        if backend.is_a?(Symbol) || backend.is_a?(String)
          factory = BUILT_IN_BACKENDS.fetch(backend.to_sym) do
            raise ConfigurationError,
              "unknown backend #{backend.inspect}; use #{BUILT_IN_BACKENDS.keys.inspect}, a backend object, " \
              "or a factory such as Mankai::Jobs::SQL.backend(...)"
          end
          begin
            return factory.call(**config.backend_options).call(context)
          rescue ArgumentError, TypeError => exception
            raise ConfigurationError, "invalid backend_options for #{backend.inspect}: #{exception.message}"
          end
        end
        return backend if backend.respond_to?(:push)
        return backend.call(context) if backend.respond_to?(:call)

        raise ConfigurationError, "backend must be a name, a backend (responds to push) or a factory (responds to call)"
      end

      # @api private
      # @since 0.3.0
      def build_library_registry(slice)
        return config.registry if config.registry && config.library_jobs.empty?

        inner = config.registry || build_registry(slice)
        fallback = slice && !slice.app? ? slice.app : nil
        Registry::Library.new(inner: inner, container: target, map: config.library_jobs, fallback_container: fallback)
      end

      # @api private
      # @since 0.1.0
      def build_registry(slice)
        return Registry::Container.new(target, namespace: config.jobs_namespace) unless slice

        Registry::Slices.new(slice.app, namespace: config.jobs_namespace)
      end

      # The Hanami app or slice this provider is registered in, if any.
      #
      # @api private
      # @since 0.1.0
      def hanami_slice
        return unless defined?(::Hanami.app?) && ::Hanami.app?

        app = ::Hanami.app
        return app if app.container.equal?(target)

        app.slices.each { |slice| return slice if slice.container.equal?(target) }
        nil
      end
    end
  end
end
