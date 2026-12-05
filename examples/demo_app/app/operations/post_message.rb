# frozen_string_literal: true

require "time"

module DemoApp
  module Operations
    # Publishes a chat message. The channel and a background job could both call this.
    class PostMessage < DemoApp::Operation
      include Deps["sockets.broadcaster"]

      # Returns Success(message id) or Failure(:empty_body) / Failure(:too_large). Each `step`
      # unwraps a Success or stops at a Failure, so the Failure reaches the channel as is.
      #
      # @api public
      # @since 0.1.0
      def call(room:, body:, user_id:)
        body = step validate(body)
        step broadcaster.call(
          Mankai::Sockets::Stream.of("chat", room),
          body: body, user_id: user_id, sent_at: Time.now.utc.iso8601
        )
      end

      private

      # @api private
      # @since 0.1.0
      def validate(body)
        text = body.to_s.strip
        text.empty? ? Failure(:empty_body) : Success(text)
      end
    end
  end
end
