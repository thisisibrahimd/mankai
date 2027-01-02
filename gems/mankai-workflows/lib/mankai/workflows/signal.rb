# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable signal delivered to a workflow via `wait_for` or `wait_for_any`.
    #
    # @api public
    # @since 0.1.0
    Signal = Data.define(:id, :name, :data, :received_at)

    # @api public
    # @since 0.1.0
    class Signal
      # @api public
      # @since 0.1.0
      def initialize(id:, name:, data: nil, received_at: nil)
        super(
          id: id.to_s.dup.freeze,
          name: name.to_sym,
          data: Values.deep_freeze(data),
          received_at: received_at.is_a?(Time) ? received_at.getutc : received_at
        )
      end
    end
  end
end
