# frozen_string_literal: true

require "time"

module DemoApp
  module Channels
    # A minimal chat channel: a room is a stream, and "speak" posts a message to it.
    class Chat < DemoApp::Channel
      include Deps["operations.post_message"]

      params do
        required(:room).filled(:integer)
      end

      # @api public
      # @since 0.1.0
      def subscribe(subscription)
        room = subscription.params.fetch(:room)
        Success(
          streams: [Mankai::Sockets::Stream.of("chat", room)],
          data: {room: room, joined_at: Time.now.utc.iso8601}
        )
      end

      # @api public
      # @since 0.1.0
      def receive(subscription, message)
        case message.name
        when "speak"
          # A Success acks the client's perform; a Failure sends it an error.
          post_message.call(
            room: subscription.params.fetch(:room),
            body: message.data[:body],
            user_id: subscription.identity.value
          )
        else
          Failure(:unknown_action)
        end
      end
    end
  end
end
