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
        base =
          case strategy
          when :polynomial then (attempt**4) + 2
          when :exponential then 3 * (2**(attempt - 1))
          when Numeric then strategy
          else
            validate!(strategy)
            strategy.arity == 1 ? strategy.call(attempt) : strategy.call(attempt, error)
          end

        jitter.to_f.positive? ? base + (base * jitter * random.rand) : base
      end

      # @api private
      # @since 0.1.0
      def validate!(strategy)
        return if STRATEGIES.include?(strategy) || strategy.is_a?(Numeric)
        return if strategy.respond_to?(:call) && strategy.respond_to?(:arity)

        raise ConfigurationError,
          "unknown backoff #{strategy.inspect}; use #{STRATEGIES.join(" or ")}, seconds, or a callable"
      end
    end
  end
end
