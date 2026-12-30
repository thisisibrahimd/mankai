# frozen_string_literal: true

module Mankai
  module Sockets
    # Publishes events on a dry-monitor notifications bus. Events are registered up front so
    # apps can subscribe before the first one fires. Payloads never contain tokens, params or
    # message data.
    #
    # @api private
    # @since 0.1.0
    class Instrumenter
      # @api private
      # @since 0.1.0
      PREFIX = "mankai.sockets"
      # @api private
      # @since 0.1.0
      EVENTS = %i[connect disconnect reject subscribe unsubscribe action broadcast error].freeze
      # @api private
      # @since 0.1.0
      attr_reader :notifications

      # @api private
      # @since 0.1.0
      def initialize(notifications = nil)
        @notifications = notifications
        @mutex = Mutex.new
        @registered = Set.new
        EVENTS.each { |event| register(event) } if notifications
      end

      # @api private
      # @since 0.1.0
      def instrument(event, payload = {})
        return yield(payload) if block_given? && !notifications
        return unless notifications

        id = register(event)
        return notifications.instrument(id, payload) unless block_given?

        result = nil
        begin
          notifications.instrument(id, payload) { result = yield(payload) }
        rescue Exception => exception # rubocop:disable Lint/RescueException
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
        @mutex.synchronize do
          unless @registered.include?(id)
            notifications.register_event(id)
            @registered << id
          end
        end
        id
      end

      # @api private
      # @since 0.1.0
      NULL = new(nil)
    end
  end
end
