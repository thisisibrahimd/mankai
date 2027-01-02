# frozen_string_literal: true

require "digest"
require "json"

module Mankai
  module Jobs
    # Unique jobs: at most one job per unique key is waiting, running or retrying at a time.
    #
    # Declared on a job with its `unique` setting:
    #
    #   config.unique = {}                              # one per distinct set of arguments
    #   config.unique = {by: :user_id}                  # one per user
    #   config.unique = {by: [:user_id, :kind], period: 3600} # one per user and kind per hour
    #   config.unique = {by: [], queue: true}           # one per queue
    #
    # - `by`: `:args` (all arguments, the default), an argument name, a list of names (`[]` for
    #   none), or a callable that receives the (symbol-keyed) arguments and returns a value
    # - `queue`: true to also tell jobs apart by queue
    # - `period`: seconds. Without it, a job stops counting once it succeeds, fails or is
    #   discarded. With it, a job that succeeded keeps counting until the period (aligned to
    #   multiples of `period` since the Unix epoch, counted from when it was enqueued) ends.
    #
    # Enqueuing a duplicate returns Failure[:duplicate, id_of_existing_job]. Enforcement is up to
    # the backend: the memory, inline, async and SQL backends enforce it.
    #
    # @api public
    # @since 0.1.0
    module Unique
      # @api private
      # @since 0.1.0
      Rule = Data.define(:by, :queue, :period) do
        # @api private
        # @since 0.1.0
        def self.from(value)
          case value
          when nil, false then nil
          when true then from({})
          when Rule then value
          when Hash
            unknown = value.keys - %i[by queue period]
            raise ConfigurationError, "unknown unique options: #{unknown.join(", ")}" if unknown.any?

            new(by: value.fetch(:by, :args), queue: value.fetch(:queue, false), period: value[:period])
          else
            raise ConfigurationError, "unique must be a Hash, got #{value.class}"
          end
        end

        # @api private
        # @since 0.1.0
        def initialize(by:, queue:, period:) # rubocop:disable Metrics/PerceivedComplexity
          valid_by = by == :args || by.is_a?(Symbol) || by.respond_to?(:call) || (by.is_a?(Array) && by.all?(Symbol))
          unless valid_by
            raise ConfigurationError,
              "unique :by must be :args, an argument name, a list of names or a callable"
          end
          raise ConfigurationError, "unique :queue must be true or false" unless [true, false].include?(queue)
          unless period.nil? || (Backoff.finite_non_negative?(period) && period.positive?)
            raise ConfigurationError, "unique :period must be a finite positive number of seconds"
          end

          super
        end

        # @param request [LockRequest]
        # @return [Lock]
        #
        # @api private
        # @since 0.1.0
        def lock_for(request)
          selected = selection(request.args, request.serialized_args, request.serializer)
          parts = {"by" => canonical(selected), "job" => request.job_key}
          parts["period"] = (request.now.to_r / period).floor if period
          parts["queue"] = request.queue if queue
          Lock.new(key: Digest::SHA256.hexdigest(JSON.generate(parts)), period: period)
        end

        private

        # @api private
        # @since 0.1.0
        def selection(args, serialized_args, serializer = Serializer.default)
          case by
          when :args then serialized_args
          when Symbol then fetch_selection_key(serialized_args, by)
          when Array then by.to_h { |name| [name.to_s, fetch_selection_key(serialized_args, name)] }
          else (serializer || Serializer.default).dump_value(call_selection(args), "unique.by")
          end
        end

        # @api private
        # @since 0.3.0
        def fetch_selection_key(serialized_args, name)
          serialized_args.fetch(name.to_s) do
            raise ConfigurationError, "unique argument #{name.inspect} is missing"
          end
        end

        # @api private
        # @since 0.3.0
        def call_selection(args)
          by.call(args)
        rescue ConfigurationError, SerializationError
          raise
        rescue StandardError => exception
          raise ConfigurationError, "unique :by callable failed (#{exception.class}: #{exception.message})"
        end

        # Sorts hash keys so equal arguments always give the same key.
        #
        # @api private
        # @since 0.1.0
        def canonical(value, depth: 0, seen: {})
          if depth > Serializer::MAX_DEPTH
            raise SerializationError, "unique value exceeds maximum nesting depth of #{Serializer::MAX_DEPTH}"
          end

          case value
          when Hash
            canonical_container(value, seen) do
              value.keys.sort.to_h { |key| [key, canonical(value[key], depth: depth + 1, seen: seen)] }
            end
          when Array
            canonical_container(value, seen) { value.map { |item| canonical(item, depth: depth + 1, seen: seen) } }
          else
            value
          end
        end

        # @api private
        # @since 0.3.0
        def canonical_container(value, seen)
          id = value.object_id
          raise SerializationError, "unique value contains a circular reference" if seen.key?(id)

          seen[id] = true
          begin
            yield
          ensure
            seen.delete(id)
          end
        end
      end

      # The concrete uniqueness carried by an enqueued job. `key` is a SHA-256 hex digest.
      #
      # @api public
      # @since 0.1.0
      Lock = Data.define(:key, :period) do
        # Whether a job that ended this way stops blocking duplicates.
        #
        # @api public
        # @since 0.1.0
        def released_by?(status)
          !(status == :succeeded && period)
        end

        # When a key held after success stops blocking duplicates: the end of the period it was
        # taken in. Keys include their period, so a held key is useless after this.
        #
        # @param enqueued_at [Time] when the job holding the key was enqueued
        # @return [Time, nil] nil without a period
        #
        # @api public
        # @since 0.2.0
        def expires_at(enqueued_at)
          return unless period

          Time.at(((enqueued_at.to_r / period).floor + 1) * period).utc
        end
      end

      # Returned by a backend's push in place of an Envelope when an equal job already exists.
      #
      # @api public
      # @since 0.1.0
      Duplicate = Data.define(:envelope, :existing_id)

      # Thread-safe in-memory bookkeeping, for backends that keep jobs in memory.
      #
      # @api public
      # @since 0.1.0
      class Locks
        # @api public
        # @since 0.1.0
        def initialize(clock: -> { Time.now.utc })
          @held = {}
          @expiring = {} # key => Time, for keys kept after success until their period ends
          @next_expiry = nil
          @clock = clock
          @mutex = Mutex.new
        end

        # @return [Duplicate, nil] nil when the envelope now holds its key (or has none)
        #
        # @api public
        # @since 0.1.0
        def acquire(envelope)
          lock = envelope.unique
          return unless lock

          @mutex.synchronize do
            drop_expired
            existing = @held[lock.key]
            return if existing == envelope.id # a retry of the job holding the key
            return Duplicate.new(envelope: envelope, existing_id: existing) if existing

            @held[lock.key] = envelope.id
            @expiring.delete(lock.key)
          end
          nil
        end

        # @api public
        # @since 0.1.0
        def release(envelope, status)
          lock = envelope.unique
          return unless lock

          @mutex.synchronize do
            next unless @held[lock.key] == envelope.id

            if lock.released_by?(status)
              @held.delete(lock.key)
              @expiring.delete(lock.key)
            else
              expires_at = lock.expires_at(envelope.enqueued_at)
              @expiring[lock.key] = expires_at
              @next_expiry = [@next_expiry, expires_at].compact.min
            end
          end
        end

        # Releases the key of a job that ran, per its outcome. A retry keeps the key, unless the
        # job will not run again (`retries: false`, e.g. inline jobs), which counts as a failure.
        #
        # @api public
        # @since 0.1.0
        def finish(envelope, outcome, retries: true)
          return release(envelope, outcome.status) unless outcome.retry?

          release(envelope, :failed) unless retries
        end

        # @api public
        # @since 0.1.0
        def clear
          @mutex.synchronize do
            @held.clear
            @expiring.clear
            @next_expiry = nil
          end
        end

        # How many keys are held, including keys kept after success until their period ends.
        #
        # @api public
        # @since 0.2.0
        def size
          @mutex.synchronize do
            drop_expired
            @held.size
          end
        end

        private

        # Call with the mutex held.
        #
        # @api private
        # @since 0.1.0
        def drop_expired
          now = @clock.call
          return if @next_expiry.nil? || @next_expiry > now

          @expiring.delete_if do |key, expires_at|
            next false if expires_at > now

            @held.delete(key)
            true
          end
          @next_expiry = @expiring.values.min
        end
      end
    end
  end
end
