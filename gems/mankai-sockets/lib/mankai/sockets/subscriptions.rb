# frozen_string_literal: true

module Mankai
  module Sockets
    # The subscriptions of one session. Only the session's mailbox touches it, so it needs no
    # lock of its own.
    #
    # @api private
    # @since 0.1.0
    class Subscriptions
      # @api private
      # @since 0.1.0
      def initialize
        @items = {}
      end

      # @api private
      # @since 0.1.0
      def add(subscription)
        @items[subscription.id] = subscription
      end

      # @api private
      # @since 0.1.0
      def remove(id)
        @items.delete(id)
      end

      # @api private
      # @since 0.1.0
      def fetch(id)
        @items.fetch(id)
      end

      # @api private
      # @since 0.1.0
      def each(&block)
        @items.each_value(&block)
      end

      # @api private
      # @since 0.1.0
      def size
        @items.size
      end

      # @api private
      # @since 0.1.0
      def key?(id)
        @items.key?(id)
      end
    end
  end
end
