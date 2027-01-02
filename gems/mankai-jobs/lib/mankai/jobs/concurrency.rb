# frozen_string_literal: true

module Mankai
  module Jobs
    # Concurrency limits for a job: at most `limit` jobs sharing a key may run at the same time.
    #
    # Declared on a job with its `concurrency` setting:
    #
    #   config.concurrency = {limit: 1, key: :account_id, duration: 300}
    #
    # - `key` is nil (one key for the whole job), a Symbol naming an argument, or a callable that
    #   receives the (symbol-keyed) arguments and returns a String.
    # - `duration` (seconds) bounds how long a slot is held if a release signal is lost. Pick a
    #   value well above the job's normal run time; if a job outlives it, another may start.
    # - `on_conflict` is :block (wait for a slot) or :discard (drop the job).
    #
    # Enforcement is up to the backend; backends that cannot enforce limits ignore them.
    #
    # @api public
    # @since 0.1.0
    module Concurrency
      # @api private
      # @since 0.1.0
      ON_CONFLICT = %i[block discard].freeze

      # @api private
      # @since 0.1.0
      Rule = Data.define(:limit, :key, :duration, :on_conflict) do
        # @api private
        # @since 0.1.0
        def self.from(value)
          case value
          when nil then nil
          when Rule then value
          when Hash
            unknown = value.keys - %i[limit key duration on_conflict]
            raise ConfigurationError, "unknown concurrency options: #{unknown.join(", ")}" if unknown.any?

            new(
              limit: value.fetch(:limit) { raise ConfigurationError, "concurrency requires :limit" },
              key: value[:key],
              duration: value.fetch(:duration, 15 * 60),
              on_conflict: value.fetch(:on_conflict, :block)
            )
          else
            raise ConfigurationError, "concurrency must be a Hash, got #{value.class}"
          end
        end

        # @api private
        # @since 0.1.0
        def initialize(limit:, key:, duration:, on_conflict:) # rubocop:disable Metrics/PerceivedComplexity
          unless limit.is_a?(Integer) && limit.positive?
            raise ConfigurationError,
              "concurrency :limit must be a positive Integer"
          end
          unless Backoff.finite_non_negative?(duration) && duration.positive?
            raise ConfigurationError,
              "concurrency :duration must be a finite positive number of seconds"
          end
          unless ON_CONFLICT.include?(on_conflict)
            raise ConfigurationError,
              "concurrency :on_conflict must be one of #{ON_CONFLICT.inspect}"
          end
          unless key.nil? || key.is_a?(Symbol) || key.respond_to?(:call)
            raise ConfigurationError, "concurrency :key must be nil, a Symbol or a callable"
          end

          super
        end

        # The lock key is the job key, followed by "/<suffix>" when the rule has a key.
        #
        # @param request [LockRequest]
        # @return [Lock]
        #
        # @api private
        # @since 0.1.0
        def lock_for(request)
          args = request.args
          suffix =
            case key
            when nil then nil
            when Symbol
              args.fetch(key) { raise ConfigurationError, "concurrency key argument #{key.inspect} is missing" }
            else
              begin
                key.call(args)
              rescue ConfigurationError
                raise
              rescue StandardError => exception
                raise ConfigurationError, "concurrency :key callable failed (#{exception.class}: #{exception.message})"
              end
            end

          suffix_text = validate_suffix!(suffix)
          Lock.new(
            key: [request.job_key, suffix_text].compact.join("/"),
            limit: limit,
            duration: duration,
            on_conflict: on_conflict
          )
        end

        private

        # @api private
        # @since 0.3.0
        def validate_suffix!(suffix)
          return nil if suffix.nil?

          text = suffix.to_s
          return text if Registry.valid_key?(text)

          raise ConfigurationError, "concurrency key must be valid UTF-8 without NUL bytes, got #{suffix.inspect}"
        end
      end

      # The concrete limit carried by an enqueued job.
      #
      # @api public
      # @since 0.1.0
      Lock = Data.define(:key, :limit, :duration, :on_conflict)
    end
  end
end
