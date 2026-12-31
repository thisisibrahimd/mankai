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
          optional(:hooks).filled(:hash)
        end

        module_function

        # @return [Hash] options with defaults
        # @raise [ConfigurationError]
        #
        # @api private
        # @since 0.1.0
        def call(options)
          options = coerce_numbers(options)
          result = Schema.call(options)
          raise ConfigurationError, "invalid mankai-jobs-sql options: #{result.errors.to_h}" if result.failure?

          values = DEFAULTS.merge(result.to_h)
          Runtime::RunMonitor.validate!(hung_after: values[:hung_after], hung_grace: values[:hung_grace])
          values[:hooks] = normalize_hooks(values[:hooks])
          values[:retention] = Retention.normalize(values[:retention])
          with_process_defaults(values)
        end

        # @api private
        # @since 0.2.0
        def with_process_defaults(values)
          values.merge(
            workers: values[:workers].map { |worker| with_fallback(WORKER_DEFAULTS.merge(worker)) },
            dispatchers: values[:dispatchers].map { |dispatcher| DISPATCHER_DEFAULTS.merge(dispatcher) }
          )
        end

        # {worker_start: callable or [callables]} -> {worker_start: [callables]}
        #
        # @api private
        # @since 0.1.0
        def normalize_hooks(hooks)
          unknown = hooks.keys.map(&:to_sym) - HOOKS
          raise ConfigurationError, "unknown hooks #{unknown.inspect}; use #{HOOKS.inspect}" if unknown.any?

          hooks.to_h do |name, callables|
            callables = Array(callables)
            raise ConfigurationError, "hook #{name} must be callable" unless callables.all? { |callable|
              callable.respond_to?(:call)
            }

            [name.to_sym, callables]
          end
        end

        # A worker whose wake-ups work polls every fallback_polling_interval, so that interval can't be
        # the shorter one. Left out, it is FALLBACK_POLLING_INTERVAL or the polling_interval, whichever
        # is longer, so 0.1 configs with long polling intervals keep working.
        #
        # @api private
        # @since 0.2.0
        def with_fallback(worker)
          polling, fallback = worker.values_at(:polling_interval, :fallback_polling_interval)
          return worker.merge(fallback_polling_interval: [FALLBACK_POLLING_INTERVAL, polling].max) if fallback.nil?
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

            options[kind] = options[kind].map do |process|
              process = process.to_h.transform_keys(&:to_sym)
              %i[polling_interval fallback_polling_interval].each do |key|
                process[key] = process[key].to_f if process[key].is_a?(Integer)
              end
              process
            end
          end
          options
        end
      end
    end
  end
end
