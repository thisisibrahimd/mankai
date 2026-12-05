# frozen_string_literal: true

module Mankai
  module Sockets
    # A websocket close code and the generic reason sent with it. Reasons never carry details
    # about the app or the failure.
    #
    # @api public
    # @since 0.1.0
    CloseCode = Data.define(:code, :reason)

    # @api public
    # @since 0.1.0
    class CloseCode
      # @api public
      # @since 0.1.0
      INVALID_FRAME = new(4400, "invalid")
      # @api public
      # @since 0.1.0
      UNAUTHORIZED = new(4401, "unauthorized")
      # @api public
      # @since 0.1.0
      HELLO_TIMEOUT = new(4408, "hello timeout")
      # @api public
      # @since 0.1.0
      DUPLICATE_ID = new(4409, "duplicate id")
      # @api public
      # @since 0.1.0
      DUPLICATE_HELLO = new(4410, "duplicate hello")
      # @api public
      # @since 0.1.0
      TOO_MANY_SUBSCRIPTIONS = new(4429, "too many subscriptions")
      # @api public
      # @since 0.1.0
      TOO_MANY_CONNECTIONS = new(4430, "too many connections")
      # @api public
      # @since 0.1.0
      SLOW_CONSUMER = new(4008, "slow consumer")
      # @api public
      # @since 0.1.0
      IDLE = new(4000, "idle")
      # @api public
      # @since 0.1.0
      GOING_AWAY = new(1001, "going away")

      # @api public
      # @since 0.1.0
      def initialize(code:, reason:)
        raise ArgumentError, "close code must be an Integer" unless code.is_a?(Integer)
        raise ArgumentError, "close reason must be a String" unless reason.is_a?(String)

        super
        freeze
      end
    end
  end
end
