# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # The `retention` option: how long finished jobs are kept, per queue.
      #
      # @api private
      # @since 0.1.0
      module Retention
        module_function

        # {"mailers" => 3600, "*" => 86_400, audit: nil} -> String keys; positive seconds or nil.
        #
        # @raise [ConfigurationError]
        #
        # @api private
        # @since 0.1.0
        def normalize(retention)
          retention.to_h do |queue, seconds|
            unless seconds.nil? || (seconds.is_a?(Numeric) && seconds.positive?)
              raise ConfigurationError,
                "retention for #{queue.inspect} must be a positive number of seconds, or nil to keep forever"
            end

            [queue.to_s, seconds]
          end
        end
      end
    end
  end
end
