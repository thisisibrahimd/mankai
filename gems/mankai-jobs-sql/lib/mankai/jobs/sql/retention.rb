# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # The `retention` option: how long jobs are kept in each state, per queue.
      #
      # A queue's value is seconds (succeeded and discarded jobs; failed jobs are kept), nil (keep
      # everything), or a hash of states to seconds or nil, where a state left out is kept forever.
      #
      # @api private
      # @since 0.1.0
      module Retention
        # States retention can delete.
        #
        # @api private
        # @since 0.2.0
        STATES = %i[succeeded discarded failed].freeze

        module_function

        # {"mailers" => 3600, audit: nil, "*" => {failed: 86_400}} ->
        # {"mailers" => {succeeded: 3600, discarded: 3600, failed: nil}, "audit" => {...nil}, "*" => {...}}
        #
        # Normalizing a normalized hash returns an equal hash.
        #
        # @raise [ConfigurationError]
        #
        # @api private
        # @since 0.1.0
        def normalize(retention)
          unless retention.is_a?(Hash)
            raise ConfigurationError, "retention must be a Hash, got #{retention.class}"
          end

          retention.to_h { |queue, value| [validate_queue(queue), states(queue, value)] }
        end

        # Whether a retention would delete anything.
        #
        # @api private
        # @since 0.2.0
        def deletes?(retention)
          normalize(retention).each_value.any? { |states| states.each_value.any? }
        end

        # @api private
        # @since 0.2.0
        def states(queue, value)
          return from_hash(queue, value) if value.is_a?(Hash)

          seconds = seconds(queue, value)
          {succeeded: seconds, discarded: seconds, failed: nil}
        end

        # @api private
        # @since 0.2.0
        def from_hash(queue, value)
          symbolized = value.transform_keys { |state| validate_state_key(queue, state) }
          unknown = symbolized.keys - STATES
          if unknown.any?
            raise ConfigurationError,
              "unknown retention states #{unknown.inspect} for #{queue.inspect}; use #{STATES.inspect}"
          end

          STATES.to_h { |state| [state, seconds(queue, symbolized[state], state)] }
        end

        # @api private
        # @since 0.3.0
        def validate_queue(queue)
          unless queue.is_a?(String) || queue.is_a?(Symbol)
            raise ConfigurationError, "retention queue key must be a String or Symbol, got #{queue.inspect}"
          end

          name = queue.to_s
          if !name.empty? && name.valid_encoding? &&
             (name.encoding == Encoding::UTF_8 || name.encoding == Encoding::US_ASCII) &&
             !name.include?("\x00")
            return name
          end

          raise ConfigurationError,
            "retention queue key must be a non-empty valid UTF-8 string without NUL bytes, got #{queue.inspect}"
        end

        # @api private
        # @since 0.3.0
        def validate_state_key(queue, state)
          if state.is_a?(String) || state.is_a?(Symbol)
            name = state.to_s
            if name.valid_encoding? && (name.encoding == Encoding::UTF_8 || name.encoding == Encoding::US_ASCII)
              return name.to_sym
            end
          end

          raise ConfigurationError,
            "unknown retention state #{state.inspect} for #{queue.inspect}; use #{STATES.inspect}"
        end

        # @api private
        # @since 0.2.0
        def seconds(queue, seconds, state = nil)
          return seconds if seconds.nil? || finite_positive?(seconds)

          raise ConfigurationError, "#{[state, "retention"].compact.join(" ")} for #{queue.inspect} must be a " \
                                    "positive number of seconds, or nil to keep forever"
        end

        # @api private
        # @since 0.3.0
        def finite_positive?(value)
          value.is_a?(Numeric) && !value.is_a?(Complex) &&
            value.respond_to?(:to_f) && value.to_f.finite? && value.positive?
        end
      end
    end
  end
end
