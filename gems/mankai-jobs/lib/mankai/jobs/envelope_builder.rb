# frozen_string_literal: true

require "dry/monads"
require "mankai/id"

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

      # Default job id type: `job_` followed by a 26-character lowercase ULID (30 bytes).
      #
      # @api private
      # @since 0.3.0
      JOB_ID = Mankai::ID::IdType.new(prefix: "job")

      # Maximum byte length of a generated job id (fits the 36-byte SQL `uuid` column).
      #
      # @api private
      # @since 0.3.0
      MAX_ID_BYTES = 36

      # Default id generator: produces time-ordered `job_` prefixed lowercase ULIDs.
      #
      # @api private
      # @since 0.3.0
      DEFAULT_ID_GENERATOR = -> { JOB_ID.generate }

      # @api private
      # @since 0.1.0
      attr_reader :registry, :clock, :serializer, :key_prefix

      # @param key_prefix [String, nil] prefix for unqualified job keys, e.g. "admin:" in a slice
      # @param queue_prefix [String, nil] prepended to every queue name, e.g. "staging" -> "staging_default"
      #
      # @api private
      # @since 0.1.0
      def initialize(registry:, clock: -> { Time.now.utc }, id_generator: DEFAULT_ID_GENERATOR,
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

      # "jobs.x" -> "admin:jobs.x" in a slice; keys that already name a slice or are reserved
      # library keys ("mankai.*") stay as they are.
      #
      # @api private
      # @since 0.1.0
      def qualify(job_key)
        job_key = job_key.to_s
        return job_key if job_key.start_with?(Registry::Library::PREFIX)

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
          id: generate_id, job: job_key, args: args, scheduled_at: scheduled_at(now, *scheduled),
          attempts: 0, enqueued_at: now, metadata: {}, **attributes
        )
      end

      # @api private
      # @since 0.3.0
      def generate_id
        id = invoke_id_generator
        unless valid_id?(id)
          raise ConfigurationError,
            "id_generator must return a non-empty valid UTF-8 String without NUL bytes of at most " \
            "#{MAX_ID_BYTES} bytes (36-character limit), got #{id.inspect}"
        end

        String.new(id, encoding: Encoding::UTF_8).freeze
      end

      # @api private
      # @since 0.3.0
      def invoke_id_generator
        unless @id_generator.respond_to?(:call)
          raise ConfigurationError, "id_generator must respond to #call, got #{@id_generator.inspect}"
        end

        @id_generator.call
      rescue ArgumentError => exception
        arity = @id_generator.respond_to?(:arity) ? @id_generator.arity : @id_generator.method(:call).arity
        if !arity.zero? && arity != -1
          raise ConfigurationError, "id_generator must accept zero arguments (#{exception.message})"
        end

        raise ConfigurationError, "id_generator failed (#{exception.class}: #{exception.message})"
      rescue StandardError => exception
        raise ConfigurationError, "id_generator failed (#{exception.class}: #{exception.message})"
      end

      # @api private
      # @since 0.3.0
      def valid_id?(id)
        id.is_a?(String) &&
          !id.empty? &&
          id.bytesize <= MAX_ID_BYTES &&
          id.valid_encoding? &&
          (id.encoding == Encoding::UTF_8 || id.encoding == Encoding::US_ASCII) &&
          !id.include?("\x00")
      end

      # @api private
      # @since 0.1.0
      def validate(job, args)
        contract = job.class.contract
        return Success(args) unless contract

        result = contract.call(serializer.load(args))
        return Failure[:invalid_args, result.errors.to_h] if result.failure?

        validated = result.to_h
        raise SerializationError, "contract result must be a Hash, got #{validated.class}" unless validated.is_a?(Hash)

        Success(retain_validated_hash(validated, args, "args"))
      end

      # Keeps JSON-safe serialized values for keys accepted by the contract, stripping undeclared
      # keys while retaining the original serialized value when a contract coerces to a Ruby type
      # (such as Date, Time, DateTime, BigDecimal or Symbol) that the configured serializer cannot
      # dump. Perform-time contract.call reproduces those coerced Ruby types.
      #
      # @api private
      # @since 0.3.0
      def retain_validated(validated, original, path)
        if plain_hash_pair?(validated, original)
          retain_validated_hash(validated, original, path)
        elsif matching_array_pair?(validated, original)
          validated.each_with_index.map { |item, index|
            retain_validated(item, original[index], "#{path}[#{index}]")
          }.freeze
        else
          dump_or_retain(validated, original, path)
        end
      end

      # @api private
      # @since 0.3.0
      def plain_hash_pair?(validated, original)
        validated.is_a?(Hash) && original.is_a?(Hash) && !serializer.tagged_hash?(original)
      end

      # @api private
      # @since 0.3.0
      def matching_array_pair?(validated, original)
        validated.is_a?(Array) && original.is_a?(Array) && validated.size == original.size
      end

      # @api private
      # @since 0.3.0
      def retain_validated_hash(validated, original, path)
        validated.each_with_object({}) do |(key, value), result|
          str_key = serializer.dump_key(key, path)
          child_path = "#{path}.#{str_key}"
          result[str_key] =
            if original.key?(str_key)
              retain_validated(value, original[str_key], child_path)
            else
              serializer.dump_value(value, child_path)
            end
        end.freeze
      end

      # @api private
      # @since 0.3.0
      def dump_or_retain(validated, original, path)
        serializer.dump_value(validated, path)
      rescue SerializationError
        original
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
