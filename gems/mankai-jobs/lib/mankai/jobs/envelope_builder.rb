# frozen_string_literal: true

require "securerandom"
require "dry/monads"

module Mankai
  module Jobs
    # Builds a validated Envelope for a job key and its arguments, without enqueuing it.
    #
    # Used by the Enqueuer and by backends that create jobs themselves (e.g. recurring tasks).
    #
    # @api private
    # @since 0.1.0
    class EnvelopeBuilder
      include Dry::Monads[:result]

      # Keywords the Runner passes to #call itself, so they cannot be job arguments.
      #
      # @api private
      # @since 0.1.0
      RESERVED_ARGUMENTS = %w[envelope steps time_limit].freeze

      # @api private
      # @since 0.1.0
      attr_reader :registry, :clock, :serializer, :key_prefix

      # @param key_prefix [String, nil] prefix for unqualified job keys, e.g. "admin:" in a slice
      # @param queue_prefix [String, nil] prepended to every queue name, e.g. "staging" -> "staging_default"
      #
      # @api private
      # @since 0.1.0
      def initialize(registry:, clock: -> { Time.now.utc }, id_generator: -> { SecureRandom.uuid },
                     serializer: Serializer.default, key_prefix: nil, queue_prefix: nil, queue_delimiter: "_")
        @registry = registry
        @clock = clock
        @id_generator = id_generator
        @serializer = serializer
        @key_prefix = key_prefix
        @queue_prefix = queue_prefix
        @queue_delimiter = queue_delimiter
      end

      # @param job_key [String] container key of the job, e.g. "jobs.send_welcome"
      # @param args [Hash] keyword arguments for the job's #call
      # @param queue [String, nil] overrides the job's queue setting
      # @param priority [Integer, nil] overrides the job's priority setting
      # @param at [Time, nil] run no earlier than this time
      # @param wait [Numeric, nil] run no earlier than this many seconds from now
      #
      # @return [Dry::Monads::Result] Success(Envelope), or Failure with one of
      #   [:unknown_job, message], [:unserializable_args, message], [:invalid_args, errors],
      #   [:invalid_options, message]
      #
      # @api private
      # @since 0.1.0
      def call(job_key, args = {}, queue: nil, priority: nil, at: nil, wait: nil)
        job_key = qualify(job_key)
        job = registry.fetch(job_key)
        return Failure[:invalid_options, "pass either at: or wait:, not both"] if at && wait

        checked_arguments(job, args).fmap do |dumped|
          envelope_for(job_key, job, dumped, queue: queue, priority: priority, scheduled: [at, wait])
        end
      rescue UnknownJobError => exception
        Failure[:unknown_job, exception.message]
      rescue SerializationError => exception
        Failure[:unserializable_args, exception.message]
      rescue ConfigurationError => exception
        Failure[:invalid_options, exception.message]
      end

      # "jobs.x" -> "admin:jobs.x" in a slice; keys that already name a slice stay as they are.
      #
      # @api private
      # @since 0.1.0
      def qualify(job_key)
        job_key = job_key.to_s
        @key_prefix && !job_key.include?(":") ? "#{@key_prefix}#{job_key}" : job_key
      end

      private

      # @return [Dry::Monads::Result] Success(JSON-safe arguments), or Failure[:invalid_args, errors]
      #
      # @api private
      # @since 0.1.0
      def checked_arguments(job, args)
        raise SerializationError, "job arguments must be a Hash, got #{args.class}" unless args.is_a?(Hash)

        reserved = args.keys.map(&:to_s) & RESERVED_ARGUMENTS
        return Failure[:invalid_args, reserved.to_h { |name| [name.to_sym, ["is reserved"]] }] if reserved.any?

        validate(job, serializer.dump(args))
      end

      # @api private
      # @since 0.1.0
      def envelope_for(job_key, job, args, queue:, priority:, scheduled:)
        now = clock.call
        attributes = job.class.envelope_attributes(
          job_key, args: serializer.load(args).transform_keys(&:to_sym), serialized_args: args, now: now,
          queue: queue, priority: priority
        ) { |name| prefixed(name) }

        Envelope.new(
          id: @id_generator.call, job: job_key, args: args, scheduled_at: scheduled_at(now, *scheduled),
          attempts: 0, enqueued_at: now, metadata: {}, **attributes
        )
      end

      # @api private
      # @since 0.1.0
      def validate(job, args)
        contract = job.class.contract
        return Success(args) unless contract

        result = contract.call(serializer.load(args))
        return Failure[:invalid_args, result.errors.to_h] if result.failure?

        Success(serializer.dump(result.to_h))
      end

      # @api private
      # @since 0.1.0
      def prefixed(queue)
        @queue_prefix ? "#{@queue_prefix}#{@queue_delimiter}#{queue}" : queue
      end

      # @api private
      # @since 0.1.0
      def scheduled_at(now, at, wait)
        if at
          raise ConfigurationError, "at must be a Time, got #{at.class}" unless at.respond_to?(:getutc)

          at.getutc
        elsif wait
          raise ConfigurationError, "wait must be a Numeric, got #{wait.class}" unless wait.is_a?(Numeric)

          now + wait
        end
      end
    end
  end
end
