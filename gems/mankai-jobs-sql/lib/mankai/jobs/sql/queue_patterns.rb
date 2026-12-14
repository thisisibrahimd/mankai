# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # The queue patterns a worker serves: exact names, "prefix*", or "*".
      #
      # @api private
      # @since 0.2.0
      module QueuePatterns
        module_function

        # @api private
        # @since 0.2.0
        def match?(pattern, queue)
          pattern.end_with?("*") ? queue.start_with?(pattern.delete_suffix("*")) : queue == pattern
        end

        # @api private
        # @since 0.2.0
        def any?(patterns, queue)
          patterns.empty? || patterns.any? { |pattern| match?(pattern, queue) }
        end
      end
    end
  end
end
