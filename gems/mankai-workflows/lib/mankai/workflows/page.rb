# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable page of listed workflow runs with a run-id cursor.
    #
    # @api public
    # @since 0.1.0
    Page = Data.define(:items, :next_cursor)

    # @api public
    # @since 0.1.0
    class Page
      # @api public
      # @since 0.1.0
      def initialize(items:, next_cursor: nil)
        super(
          items: Array(items).dup.freeze,
          next_cursor: next_cursor&.dup&.freeze
        )
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def empty?
        items.empty?
      end
    end
  end
end
