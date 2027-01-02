# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable retry policy for activities, supporting constant, linear, and exponential backoff,
    # seconds-range jitter, attempt/duration limits, and `retry_on`/`discard_on` error matchers.
    #
    # @api public
    # @since 0.1.0
    RetryPolicy = Data.define(
      :backoff,
      :delay,
      :max_delay,
      :jitter,
      :max_attempts,
      :max_attempt_duration,
      :max_duration,
      :retry_on,
      :discard_on
    )

    # @api public
    # @since 0.1.0
    class RetryPolicy
      # Supported backoff strategies.
      #
      # @api public
      # @since 0.1.0
      BACKOFF_KINDS = %i[constant linear exponential].freeze

      # Hard ceiling on computed delay (seconds) to avoid floating-point or timestamp overflow.
      #
      # @api private
      # @since 0.1.0
      MAX_COMPUTED_DELAY = 31_536_000.0 # 1 year

      # Maximum exponent used for exponential backoff before clamping.
      #
      # @api private
      # @since 0.1.0
      MAX_EXPONENT = 60

      # @api public
      # @since 0.1.0
      def initialize(
        backoff: :exponential,
        delay: 1.0,
        max_delay: nil,
        jitter: 0.0..0.0,
        max_attempts: 1,
        max_attempt_duration: nil,
        max_duration: nil,
        retry_on: [].freeze,
        discard_on: [].freeze
      )
        backoff_sym = validate_backoff!(backoff)
        delay_val = validate_non_negative_real!(delay, :delay)
        max_delay_val = max_delay.nil? ? nil : validate_non_negative_real!(max_delay, :max_delay)
        jitter_val = validate_jitter!(jitter)
        max_attempts_val = validate_max_attempts!(max_attempts)
        max_attempt_dur = optional_positive_real!(max_attempt_duration, :max_attempt_duration)
        max_dur = optional_positive_real!(max_duration, :max_duration)
        retry_list = validate_matchers!(retry_on, :retry_on)
        discard_list = validate_matchers!(discard_on, :discard_on)

        super(
          backoff: backoff_sym,
          delay: delay_val,
          max_delay: max_delay_val,
          jitter: jitter_val,
          max_attempts: max_attempts_val,
          max_attempt_duration: max_attempt_dur,
          max_duration: max_dur,
          retry_on: retry_list,
          discard_on: discard_list
        )
      end

      # Decides whether a failed attempt should be retried.
      #
      # @param attempt [Integer] 1-based attempt number that just failed
      # @param error_class [String, Class, nil] exception class name or Class
      # @param error_ancestors [Array<String>, nil] ancestor class names of the exception
      # @param error_type [String, nil] Problem type (e.g. `"timeout"`, `"activity"`)
      # @param elapsed [Numeric] seconds elapsed since first scheduling
      # @param attempt_elapsed [Numeric] seconds elapsed during this attempt
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def retry?(attempt:, error_class: nil, error_ancestors: nil, error_type: nil, elapsed: 0.0, attempt_elapsed: 0.0)
        return false if budget_exhausted?(attempt: attempt, elapsed: elapsed, attempt_elapsed: attempt_elapsed)

        match_ctx = {error_class: error_class, error_ancestors: error_ancestors, error_type: error_type}
        return false if matches_any?(discard_on, **match_ctx)
        return true if retry_on.empty?

        matches_any?(retry_on, **match_ctx)
      end

      # Computes the wait delay in seconds before the next retry after `attempt` failed.
      #
      # @param attempt [Integer] 1-based attempt number that just failed (1 -> delay before attempt 2)
      # @param random [#rand] random number generator used for jitter
      # @return [Float]
      #
      # @api public
      # @since 0.1.0
      def delay_for(attempt, random: Random.new)
        unless attempt.is_a?(Integer) && attempt >= 1
          raise ArgumentError, "attempt must be a positive Integer, got #{attempt.inspect}"
        end

        base = base_delay_for(attempt)
        base = [base, max_delay].min if max_delay
        jitter_offset = sample_jitter(random)
        total = base + jitter_offset
        total = [total, max_delay].min if max_delay && jitter_offset.zero?
        [total, MAX_COMPUTED_DELAY].min.to_f
      end

      # Serializes this policy to a JSON-safe Hash.
      #
      # @return [Hash{String => Object}]
      #
      # @api private
      # @since 0.1.0
      def to_h
        {
          "backoff" => backoff.to_s,
          "delay" => delay,
          "max_delay" => max_delay,
          "jitter" => [jitter.begin, jitter.end],
          "max_attempts" => max_attempts == :unlimited ? "unlimited" : max_attempts,
          "max_attempt_duration" => max_attempt_duration,
          "max_duration" => max_duration,
          "retry_on" => retry_on.map(&:to_s),
          "discard_on" => discard_on.map(&:to_s)
        }
      end

      class << self
        # Coerces a RetryPolicy, Hash, or nil into a RetryPolicy.
        #
        # @param value [RetryPolicy, Hash, nil]
        # @return [RetryPolicy]
        #
        # @api public
        # @since 0.1.0
        def coerce(value)
          return value if value.is_a?(self)
          return new if value.nil?
          unless value.is_a?(Hash)
            raise ArgumentError, "retry_policy must be a RetryPolicy, Hash, or nil, got #{value.class}"
          end

          from_h(value)
        end

        # Deserializes a RetryPolicy from a JSON or symbol-keyed Hash.
        #
        # @param hash [Hash]
        # @return [RetryPolicy]
        #
        # @api private
        # @since 0.1.0
        def from_h(hash)
          return hash if hash.is_a?(self)

          kwargs = extract_hash_options(hash)
          normalize_deserialized_options!(kwargs)
          new(**kwargs)
        end

        private

        # @api private
        # @since 0.1.0
        def extract_hash_options(hash)
          members.each_with_object({}) do |key, out|
            str_key = key.name
            if hash.key?(key)
              out[key] = hash[key]
            elsif hash.key?(str_key)
              out[key] = hash[str_key]
            end
          end
        end

        # @api private
        # @since 0.1.0
        def normalize_deserialized_options!(kwargs)
          kwargs[:backoff] = kwargs[:backoff].to_sym if kwargs[:backoff].is_a?(String)
          if kwargs[:jitter].is_a?(Array) && kwargs[:jitter].length == 2
            kwargs[:jitter] = kwargs[:jitter][0]..kwargs[:jitter][1]
          end
          kwargs[:max_attempts] = :unlimited if kwargs[:max_attempts] == "unlimited"
        end
      end

      private

      # @api private
      # @since 0.1.0
      def budget_exhausted?(attempt:, elapsed:, attempt_elapsed:)
        return true if max_attempts != :unlimited && attempt >= max_attempts
        return true if max_duration && elapsed >= max_duration
        return true if max_attempt_duration && attempt_elapsed > max_attempt_duration

        false
      end

      # @api private
      # @since 0.1.0
      def optional_positive_real!(value, name)
        return nil if value.nil?

        validate_positive_real!(value, name)
      end

      # @api private
      # @since 0.1.0
      def base_delay_for(attempt)
        case backoff
        when :constant
          delay
        when :linear
          scaled = delay * attempt
          scaled.finite? ? [scaled, MAX_COMPUTED_DELAY].min : MAX_COMPUTED_DELAY
        when :exponential
          exponent = [attempt - 1, MAX_EXPONENT].min
          scaled = delay * (2**exponent)
          scaled.finite? ? [scaled, MAX_COMPUTED_DELAY].min : MAX_COMPUTED_DELAY
        end
      end

      # @api private
      # @since 0.1.0
      def sample_jitter(random)
        low = jitter.begin.to_f
        high = jitter.end.to_f
        return low if low == high

        low + (random.rand * (high - low))
      end

      # @api private
      # @since 0.1.0
      def matches_any?(matchers, error_class:, error_ancestors:, error_type:)
        return false if matchers.empty?

        ancestors = resolve_ancestors(error_class, error_ancestors)
        matchers.any? do |matcher|
          case matcher
          when String
            ancestors.include?(matcher) || error_type == matcher
          when Symbol
            error_type == matcher.name
          end
        end
      end

      # @api private
      # @since 0.1.0
      def resolve_ancestors(error_class, error_ancestors)
        return error_ancestors if error_ancestors.is_a?(Array) && !error_ancestors.empty?

        case error_class
        when Module
          error_class.ancestors.filter_map(&:name)
        when String
          [error_class]
        else
          []
        end
      end

      # @api private
      # @since 0.1.0
      def validate_backoff!(value)
        sym = value.is_a?(String) ? value.to_sym : value
        return sym if BACKOFF_KINDS.include?(sym)

        raise ArgumentError, "backoff must be one of #{BACKOFF_KINDS.inspect}, got #{value.inspect}"
      end

      # @api private
      # @since 0.1.0
      def validate_non_negative_real!(value, name)
        unless real_number?(value) && value.finite? && value >= 0 && value <= MAX_COMPUTED_DELAY
          raise ArgumentError,
            "#{name} must be a finite non-negative number <= #{MAX_COMPUTED_DELAY}, got #{value.inspect}"
        end

        value.to_f
      end

      # @api private
      # @since 0.1.0
      def validate_positive_real!(value, name)
        unless real_number?(value) && value.finite? && value.positive? && value <= MAX_COMPUTED_DELAY
          raise ArgumentError, "#{name} must be a finite positive number <= #{MAX_COMPUTED_DELAY}, got #{value.inspect}"
        end

        value.to_f
      end

      # @api private
      # @since 0.1.0
      def validate_jitter!(value)
        return 0.0..0.0 if value.nil? || value == 0 || value == 0.0
        unless value.is_a?(Range) && !value.begin.nil? && !value.end.nil?
          raise ArgumentError, "jitter must be a bounded Range of seconds (e.g. 0..1), got #{value.inspect}"
        end

        low = validate_non_negative_real!(value.begin, :"jitter.begin")
        high = validate_non_negative_real!(value.end, :"jitter.end")
        if low > high
          raise ArgumentError, "jitter range begin (#{low}) must be <= end (#{high})"
        end

        low..high
      end

      # @api private
      # @since 0.1.0
      def validate_max_attempts!(value)
        return :unlimited if value == :unlimited
        unless value.is_a?(Integer) && value >= 1
          raise ArgumentError, "max_attempts must be a positive Integer or :unlimited, got #{value.inspect}"
        end

        value
      end

      # @api private
      # @since 0.1.0
      def validate_matchers!(value, name)
        list = value.is_a?(Array) ? value : [value].compact
        list.map { |entry|
          case entry
          when Module
            unless entry.name
              raise ArgumentError, "#{name} does not accept anonymous classes/modules"
            end

            entry.name.dup.freeze
          when String
            raise ArgumentError, "#{name} entries must be non-empty Strings" if entry.empty?

            entry.dup.freeze
          when Symbol
            entry.name.dup.freeze
          else
            raise ArgumentError,
              "#{name} entries must be Exception classes, class names, or Symbols, got #{entry.inspect}"
          end
        }.freeze
      end

      # @api private
      # @since 0.1.0
      def real_number?(value)
        value.is_a?(Integer) || value.is_a?(Float)
      end
    end
  end
end
