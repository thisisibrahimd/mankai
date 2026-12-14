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
          retention.to_h { |queue, value| [queue.to_s, states(queue, value)] }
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
          value = value.transform_keys { |state| state.to_s.to_sym }
          unknown = value.keys - STATES
          if unknown.any?
            raise ConfigurationError,
              "unknown retention states #{unknown.inspect} for #{queue.inspect}; use #{STATES.inspect}"
          end

          STATES.to_h { |state| [state, seconds(queue, value[state], state)] }
        end

        # @api private
        # @since 0.2.0
        def seconds(queue, seconds, state = nil)
          return seconds if seconds.nil? || (seconds.is_a?(Numeric) && seconds.positive?)

          raise ConfigurationError, "#{[state, "retention"].compact.join(" ")} for #{queue.inspect} must be a " \
                                    "positive number of seconds, or nil to keep forever"
        end
      end
    end
  end
end
