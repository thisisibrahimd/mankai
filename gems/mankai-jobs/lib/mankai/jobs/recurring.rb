# frozen_string_literal: true

require "fugit"
require "yaml"
require "dry/schema"

module Mankai
  module Jobs
    # Recurring task definitions. Backends that support them (see Backend#push_recurring) run a
    # scheduler that enqueues each task when it is due, at most once per run time.
    #
    #   config.recurring = {
    #     "clear_finished" => {job: "jobs.clear_finished", schedule: "every hour"},
    #     "daily_digest"   => {job: "jobs.send_digest", schedule: "0 7 * * *", args: {kind: "daily"}}
    #   }
    #
    # or from a YAML file, read explicitly:
    #
    #   config.recurring = Mankai::Jobs::Recurring.load_yaml("config/recurring.yml", env: Hanami.env)
    #
    # `schedule` is a cron line or a fugit "cronish" phrase ("every 5 minutes", "every day at 7am").
    # Runs missed while no scheduler is running are not backfilled.
    #
    # @api public
    # @since 0.1.0
    module Recurring
      # @api private
      # @since 0.1.0
      Schema = Dry::Schema.Params do
        required(:job).filled(:string)
        required(:schedule).filled(:string)
        optional(:args).hash
        optional(:queue).filled(:string)
        optional(:priority).filled(:integer)
        optional(:description).maybe(:string)
      end

      # @api private
      # @since 0.1.0
      Task = Data.define(:key, :job, :schedule, :cron, :args, :queue, :priority, :description) do
        # @return [Time] the first run time strictly after `time`
        #
        # @api private
        # @since 0.1.0
        def next_time(time)
          cron.next_time(time).to_t.getutc
        end

        # @api private
        # @since 0.1.0
        def enqueue_options
          {queue: queue, priority: priority}.compact
        end
      end

      module_function

      # @param definitions [Hash{String => Hash}]
      # @return [Array<Task>]
      # @raise [ConfigurationError] listing every invalid task
      #
      # @api public
      # @since 0.1.0
      def build(definitions) # rubocop:disable Metrics/AbcSize
        errors = []
        tasks = (definitions || {}).map do |key, definition|
          result = Schema.call(definition.to_h)
          if result.failure?
            errors << "#{key}: #{result.errors.to_h}"
            next
          end

          attrs = result.to_h
          cron = cron_for(attrs[:schedule])
          unless cron
            errors << "#{key}: schedule #{attrs[:schedule].inspect} is not a cron line or a supported phrase"
            next
          end

          Task.new(
            key: key.to_s,
            job: attrs[:job],
            schedule: attrs[:schedule],
            cron: cron,
            args: attrs.fetch(:args, {}),
            queue: attrs[:queue],
            priority: attrs[:priority],
            description: attrs[:description]
          )
        end
        raise ConfigurationError, "invalid recurring tasks:\n  #{errors.join("\n  ")}" if errors.any?

        tasks
      end

      # @api private
      # @since 0.1.0
      def cron_for(schedule)
        cron = Fugit.parse_cronish(schedule)
        return cron if !cron || cron.zone

        # Without a zone, Fugit uses the host's local time; schedules and next_time are UTC.
        Fugit.parse_cronish("#{schedule} UTC") || cron
      end

      # Reads task definitions for one environment from a YAML file shaped like
      #
      #   production:
      #     daily_digest:
      #       job: jobs.send_digest
      #       schedule: "0 7 * * *"
      #
      # @return [Hash] definitions for `env` (empty if the file or env section is missing)
      #
      # @api public
      # @since 0.1.0
      def load_yaml(path, env:)
        return {} unless File.exist?(path)

        data = YAML.safe_load_file(path, aliases: true) || {}
        data.fetch(env.to_s, {}) || {}
      end
    end
  end
end
