# frozen_string_literal: true

require "dry/schema"

module Mankai
  module Jobs
    module SQL
      # Validates and fills in defaults for the options given to
      # Mankai::Jobs::SQL.backend(...).
      #
      # @api private
      # @since 0.1.0
      module Options
        # @api private
        # @since 0.1.0
        WORKER_DEFAULTS = {queues: ["*"], threads: 3, processes: 1, polling_interval: 0.1}.freeze
        # Seconds between a worker's polls while wake-ups work, unless its polling_interval is longer.
        #
        # @api private
        # @since 0.2.0
        FALLBACK_POLLING_INTERVAL = 5.0
        # @api private
        # @since 0.1.0
        DISPATCHER_DEFAULTS = {polling_interval: 1, batch_size: 500, concurrency_maintenance_interval: 600}.freeze

        # Lifecycle hooks: each is called with the process (in that process) when it starts or stops.
        #
        # @api private
        # @since 0.1.0
        HOOKS = %i[
          supervisor_start supervisor_stop worker_start worker_stop
          dispatcher_start dispatcher_stop scheduler_start scheduler_stop
        ].freeze

        # What a worker does about a hung run: report it, or also recover it by restarting.
        #
        # @api private
        # @since 0.2.0
        ON_HUNG = %i[report restart].freeze

        # How workers learn that jobs are ready: :auto picks the database's mechanism, :poll only polls.
        #
        # @api private
        # @since 0.2.0
        WAKEUPS = %i[auto poll].freeze

        # @api private
        # @since 0.1.0
        DEFAULTS = {
          gateway: "db.gateway",
          table_prefix: "jobs_",
          preserve_finished: true,
          in_transaction: :join,
          heartbeat_interval: 60,
          alive_threshold: 300,
          shutdown_timeout: 5,
          workers: [WORKER_DEFAULTS],
          dispatchers: [DISPATCHER_DEFAULTS],
          scheduler: true,
          dynamic_recurring_tasks: false,
          recurring_reload_interval: 5,
          silence_polling: true,
          fork_boot_timeout: 300,
          retention: {},
          retention_interval: 600,
          hung_after: 3600,
          hung_grace: 60,
          on_hung: :report,
          wakeup: :auto,
          hooks: {}
        }.freeze

        # @api private
        # @since 0.1.0
        Schema = Dry::Schema.define do
          optional(:gateway)
          optional(:table_prefix).filled(:string, format?: Tables::PREFIX_PATTERN)
          optional(:preserve_finished).filled(:bool)
          optional(:in_transaction).filled(:symbol, included_in?: %i[join after_commit raise])
          optional(:heartbeat_interval).filled(:integer, gt?: 0)
          optional(:alive_threshold).filled(:integer, gt?: 0)
          optional(:shutdown_timeout).filled(:integer, gteq?: 0)
          optional(:workers).array(:hash) do
            optional(:queues).array(:string)
            optional(:threads).filled(:integer, gt?: 0)
            optional(:processes).filled(:integer, gt?: 0)
            optional(:polling_interval).filled(:float, gt?: 0)
            optional(:fallback_polling_interval).filled(:float, gt?: 0)
          end
          optional(:dispatchers).array(:hash) do
            optional(:polling_interval).filled(:float, gt?: 0)
            optional(:batch_size).filled(:integer, gt?: 0)
            optional(:concurrency_maintenance_interval).filled(:integer, gt?: 0)
          end
          optional(:scheduler).filled(:bool)
          optional(:dynamic_recurring_tasks).filled(:bool)
          optional(:recurring_reload_interval).filled(:integer, gt?: 0)
          optional(:silence_polling).filled(:bool)
          optional(:fork_boot_timeout).filled(:integer, gt?: 0)
          optional(:retention).value(:hash)
          optional(:retention_interval).filled(:integer, gt?: 0)
          # Checked by Runtime::RunMonitor.validate!: positive seconds (hung_after may be nil).
          optional(:hung_after)
          optional(:hung_grace)
          optional(:on_hung).filled(:symbol, included_in?: ON_HUNG)
          optional(:wakeup).filled(:symbol, included_in?: WAKEUPS)
          optional(:hooks).value(:hash)
        end

        module_function

        # @return [Hash] options with defaults
        # @raise [ConfigurationError]
        #
        # @api private
        # @since 0.1.0
        def call(options)
          unless options.is_a?(Hash)
            raise ConfigurationError, "mankai-jobs-sql options must be a Hash, got #{options.class}"
          end

          validate_table_prefix!(options)
          coerced = coerce_numbers(options)
          result = Schema.call(coerced)
          raise ConfigurationError, "invalid mankai-jobs-sql options: #{result.errors.to_h}" if result.failure?

          values = DEFAULTS.merge(result.to_h)
          validate_hung_options!(values)
          values[:hooks] = normalize_hooks(values[:hooks])
          values[:retention] = Retention.normalize(values[:retention])
          with_process_defaults(values)
        end

        # @api private
        # @since 0.3.0
        def validate_table_prefix!(options)
          return unless options.key?(:table_prefix)

          prefix = options[:table_prefix]
          return if prefix.is_a?(String) && Tables.valid_prefix?(prefix)

          raise ConfigurationError,
            "invalid table_prefix #{prefix.inspect}; must match #{Tables::PREFIX_PATTERN.inspect}"
        end

        # @api private
        # @since 0.3.0
        def validate_hung_options!(values)
          unless values[:hung_after].nil? || Retention.finite_positive?(values[:hung_after])
            raise ConfigurationError, "hung_after must be a finite positive number of seconds, or nil"
          end
          unless Retention.finite_positive?(values[:hung_grace])
            raise ConfigurationError, "hung_grace must be a finite positive number of seconds"
          end

          Runtime::RunMonitor.validate!(hung_after: values[:hung_after], hung_grace: values[:hung_grace])
        end

        # @api private
        # @since 0.2.0
        def with_process_defaults(values)
          values.merge(
            workers: values[:workers].map { |worker| with_fallback(WORKER_DEFAULTS.merge(worker)) },
            dispatchers: values[:dispatchers].map do |dispatcher|
              validate_dispatcher(DISPATCHER_DEFAULTS.merge(dispatcher))
            end
          )
        end

        # @api private
        # @since 0.3.0
        def validate_dispatcher(dispatcher)
          unless Retention.finite_positive?(dispatcher[:polling_interval])
            raise ConfigurationError,
              "dispatcher polling_interval must be a finite positive number, " \
              "got #{dispatcher[:polling_interval].inspect}"
          end

          dispatcher
        end

        # {worker_start: callable or [callables]} -> {worker_start: [callables]}
        #
        # @api private
        # @since 0.1.0
        def normalize_hooks(hooks)
          symbolized = hooks.transform_keys { |key| validate_hook_key(key) }
          unknown = symbolized.keys - HOOKS
          raise ConfigurationError, "unknown hooks #{unknown.inspect}; use #{HOOKS.inspect}" if unknown.any?

          symbolized.to_h do |name, callables|
            list = callables.is_a?(Array) ? callables : [callables]
            unless list.all? { |callable| callable.respond_to?(:call) }
              raise ConfigurationError, "hook #{name} must be callable"
            end

            [name, list]
          end
        end

        # @api private
        # @since 0.3.0
        def validate_hook_key(key)
          if key.is_a?(String) || key.is_a?(Symbol)
            name = key.to_s
            if name.valid_encoding? && (name.encoding == Encoding::UTF_8 || name.encoding == Encoding::US_ASCII)
              return name.to_sym
            end
          end

          raise ConfigurationError, "unknown hook #{key.inspect}; use #{HOOKS.inspect}"
        end

        # A worker whose wake-ups work polls every fallback_polling_interval, so that interval can't be
        # the shorter one. Left out, it is FALLBACK_POLLING_INTERVAL or the polling_interval, whichever
        # is longer, so 0.1 configs with long polling intervals keep working.
        #
        # @api private
        # @since 0.2.0
        def with_fallback(worker)
          polling, fallback = worker.values_at(:polling_interval, :fallback_polling_interval)
          unless Retention.finite_positive?(polling)
            raise ConfigurationError,
              "worker polling_interval must be a finite positive number, got #{polling.inspect}"
          end
          return worker.merge(fallback_polling_interval: [FALLBACK_POLLING_INTERVAL, polling].max) if fallback.nil?
          unless Retention.finite_positive?(fallback)
            raise ConfigurationError,
              "worker fallback_polling_interval must be a finite positive number, got #{fallback.inspect}"
          end
          return worker if fallback >= polling

          raise ConfigurationError,
            "fallback_polling_interval (#{fallback}) must be at least polling_interval (#{polling}) " \
            "for workers #{worker[:queues].inspect}"
        end

        # Polling intervals are often written as integers; accept them.
        #
        # @api private
        # @since 0.1.0
        def coerce_numbers(options)
          options = options.dup
          %i[workers dispatchers].each do |kind|
            next unless options[kind].is_a?(Array)

            options[kind] = options[kind].map { |process| coerce_process_numbers(process) }
          end
          options
        end

        # @api private
        # @since 0.3.0
        def coerce_process_numbers(process)
          return process unless process.is_a?(Hash)

          normalized = process.transform_keys { |key| safe_symbolize_key(key) }
          %i[polling_interval fallback_polling_interval].each do |key|
            normalized[key] = normalized[key].to_f if normalized[key].is_a?(Integer)
          end
          normalized
        end

        # @api private
        # @since 0.3.0
        def safe_symbolize_key(key)
          return key unless key.is_a?(String) && key.valid_encoding?
          return key unless key.encoding == Encoding::UTF_8 || key.encoding == Encoding::US_ASCII

          key.to_sym
        end
      end
    end
  end
end
