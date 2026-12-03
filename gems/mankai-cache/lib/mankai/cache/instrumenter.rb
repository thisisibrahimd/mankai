# frozen_string_literal: true

module Mankai
  class Cache
    # Publishes events on a dry-monitor notifications bus, such as a Hanami app's "notifications"
    # component. Without a bus, events are skipped.
    #
    # Events (each "mankai.cache.<name>"):
    #   read          key:, hit:
    #   read_multi    keys:, hits:
    #   fetch         key:, hit:
    #   write         key:
    #   write_multi   keys:
    #   delete        key:
    #   delete_multi  keys:
    #   increment     key:, amount:
    #   clear
    #   cleanup
    #
    # @api private
    # @since 0.1.0
    class Instrumenter
      # @api private
      # @since 0.1.0
      PREFIX = "mankai.cache"
      # @api private
      # @since 0.1.0
      EVENTS = %i[read read_multi fetch write write_multi delete delete_multi increment clear cleanup].freeze

      attr_reader :notifications

      # @api private
      # @since 0.1.0
      def initialize(notifications = nil)
        @notifications = notifications
        @registered = Set.new
        # Registered up front, so the app can subscribe before the first event.
        EVENTS.each { |event| register(event) } if notifications
      end

      # Runs the block inside the event, returning the block's result. The block may add to the
      # payload (e.g. whether a read was a hit).
      #
      # @api private
      # @since 0.1.0
      def instrument(event, payload = {})
        return yield(payload) unless notifications

        id = register(event)
        result = nil
        begin
          notifications.instrument(id, payload) { result = yield(payload) }
        rescue Exception => exception # rubocop:disable Lint/RescueException
          # dry-monitor skips the event when the block raises; publish it with the error instead.
          notifications.instrument(id, payload.merge(exception: exception))
          raise
        end
        result
      end

      private

      # @api private
      # @since 0.1.0
      def register(event)
        id = :"#{PREFIX}.#{event}"
        unless @registered.include?(id)
          notifications.register_event(id)
          @registered << id
        end
        id
      end

      # @api private
      # @since 0.1.0
      NULL = new(nil)
    end
  end
end
