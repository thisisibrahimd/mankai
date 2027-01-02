# frozen_string_literal: true

module Mankai
  module Jobs
    # Computes the delay (in seconds) before a retry.
    #
    # @api private
    # @since 0.1.0
    module Backoff
      # @api private
      # @since 0.1.0
      STRATEGIES = %i[polynomial exponential].freeze

      # Upper bound (in seconds) for built-in backoff strategies so large attempt counts cannot
      # overflow Float or Time arithmetic.
      #
      # @api private
      # @since 0.3.0
      MAX_DELAY = 365 * 86_400

      module_function

      # @param strategy [Symbol, Numeric, #call] :polynomial, :exponential, seconds, or a callable
      #   receiving the attempt number (and, if it takes two arguments, the error)
      # @param attempt [Integer] the attempt that just failed (1 for the first run)
      # @param error [Exception, ErrorInfo, nil] passed to two-argument callables
      # @param jitter [Float] fraction of random extra delay, 0 to disable
      #
      # @api private
      # @since 0.1.0
      def delay(strategy, attempt, error: nil, jitter: 0.0, random: Random)
        base = base_delay(strategy, attempt, error)
        validate_delay!(base, "backoff delay")

        jitter_value = validate_jitter!(jitter)
        total = jitter_value.positive? ? base + (base * jitter_value * random.rand) : base
        validate_delay!(total, "backoff delay")
        total
      end

      # @api private
      # @since 0.1.0
      def validate!(strategy)
        return if STRATEGIES.include?(strategy)

        if strategy.is_a?(Numeric)
          validate_delay!(strategy, "backoff")
          return
        end
        return if strategy.respond_to?(:call) && strategy.respond_to?(:arity)

        raise ConfigurationError,
          "unknown backoff #{strategy.inspect}; use #{STRATEGIES.join(" or ")}, seconds, or a callable"
      end

      # @api private
      # @since 0.3.0
      def base_delay(strategy, attempt, error)
        case strategy
        when :polynomial then attempt >= 75 ? MAX_DELAY : [(attempt**4) + 2, MAX_DELAY].min
        when :exponential then attempt >= 25 ? MAX_DELAY : [3 * (2**(attempt - 1)), MAX_DELAY].min
        when Numeric then strategy
        else
          validate!(strategy)
          strategy.arity == 1 ? strategy.call(attempt) : strategy.call(attempt, error)
        end
      end

      # @api private
      # @since 0.3.0
      def validate_delay!(value, label)
        return if finite_non_negative?(value)

        raise ConfigurationError, "#{label} must be a finite non-negative number, got #{value.inspect}"
      end

      # @api private
      # @since 0.3.0
      def validate_jitter!(jitter)
        return 0.0 if jitter.nil?

        validate_delay!(jitter, "jitter")
        jitter.to_f
      end

      # @api private
      # @since 0.3.0
      def finite_non_negative?(value)
        return false unless value.is_a?(Numeric) && !value.is_a?(Complex)

        float = value.to_f
        float.finite? && value >= 0
      rescue NoMethodError, TypeError, RangeError
        false
      end
    end
  end
end
