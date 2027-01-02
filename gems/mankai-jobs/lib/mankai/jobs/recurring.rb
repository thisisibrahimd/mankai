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
      def build(definitions)
        unless definitions.nil? || definitions.is_a?(Hash)
          raise ConfigurationError, "recurring definitions must be a Hash, got #{definitions.class}"
        end

        errors = []
        tasks = (definitions || {}).map do |key, definition|
          build_task(key, definition, errors)
        end
        raise ConfigurationError, "invalid recurring tasks:\n  #{errors.join("\n  ")}" if errors.any?

        tasks
      end

      # @api private
      # @since 0.3.0
      def build_task(key, definition, errors)
        key_str = validate_task_key(key, errors)
        return unless key_str

        attrs = validate_task_definition(key_str, definition, errors)
        return unless attrs

        cron = cron_for(attrs[:schedule])
        unless cron
          errors << "#{key_str}: schedule #{attrs[:schedule].inspect} is not a cron line or a supported phrase"
          return
        end

        Task.new(
          key: key_str, job: attrs[:job], schedule: attrs[:schedule], cron: cron,
          args: attrs.fetch(:args, {}), queue: attrs[:queue], priority: attrs[:priority],
          description: attrs[:description]
        )
      end

      # @api private
      # @since 0.3.0
      def validate_task_key(key, errors)
        if key.is_a?(String) || key.is_a?(Symbol)
          key_str = key.to_s
          return key_str if Registry.valid_key?(key_str) && !key_str.strip.empty?
        end

        errors << "#{key.inspect}: task key must be a non-empty valid UTF-8 String without NUL bytes"
        nil
      end

      # @api private
      # @since 0.3.0
      def validate_task_definition(key, definition, errors)
        unless definition.is_a?(Hash)
          errors << "#{key}: definition must be a Hash, got #{definition.class}"
          return
        end

        result = Schema.call(definition)
        if result.failure?
          errors << "#{key}: #{result.errors.to_h}"
          return
        end

        attrs = result.to_h
        return attrs if valid_task_strings?(key, attrs, errors)

        nil
      end

      # @api private
      # @since 0.3.0
      def valid_task_strings?(key, attrs, errors)
        unless Registry.valid_key?(attrs[:job]) && !attrs[:job].strip.empty?
          errors << "#{key}: job must be a non-empty valid UTF-8 String without NUL bytes"
          return false
        end
        if attrs[:queue] && (!Registry.valid_key?(attrs[:queue]) || attrs[:queue].strip.empty?)
          errors << "#{key}: queue must be a non-empty valid UTF-8 String without NUL bytes"
          return false
        end

        true
      end

      # @api private
      # @since 0.1.0
      def cron_for(schedule)
        return unless Registry.valid_key?(schedule)

        cron = Fugit.parse_cronish(schedule)
        return cron if !cron || cron.zone

        # Without a zone, Fugit uses the host's local time; schedules and next_time are UTC.
        Fugit.parse_cronish("#{schedule} UTC") || cron
      rescue StandardError
        nil
      end

      # Reads task definitions for one environment from a YAML file shaped like
      #
      #   production:
      #     daily_digest:
      #       job: jobs.send_digest
      #       schedule: "0 7 * * *"
      #
      # @param aliases [Boolean] enable YAML aliases (default: false to avoid alias expansion DoS)
      # @return [Hash] definitions for `env` (empty if the file or env section is missing)
      # @raise [ConfigurationError] on invalid YAML or non-Hash root/environment sections
      #
      # @api public
      # @since 0.1.0
      def load_yaml(path, env:, aliases: false)
        return {} unless File.exist?(path)

        data = YAML.safe_load_file(path, aliases: aliases)
        return {} if data.nil?
        unless data.is_a?(Hash)
          raise ConfigurationError, "recurring YAML root must be a mapping, got #{data.class}"
        end

        section = data.fetch(env.to_s, nil)
        return {} if section.nil?
        return section if section.is_a?(Hash)

        raise ConfigurationError,
          "recurring YAML section for #{env.to_s.inspect} must be a mapping, got #{section.class}"
      rescue Psych::Exception => exception
        raise ConfigurationError, "invalid recurring YAML in #{path}: #{exception.message}"
      end
    end
  end
end
