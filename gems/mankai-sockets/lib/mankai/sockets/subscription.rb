# frozen_string_literal: true

module Mankai
  module Sockets
    # One client subscription. The streams are empty until the channel's `subscribe` succeeds,
    # and replace the old collection with `with(streams:)`.
    #
    # @api public
    # @since 0.1.0
    Subscription = Data.define(:id, :channel, :params, :identity, :streams, :session_id)

    # @api public
    # @since 0.1.0
    class Subscription
      # @api public
      # @since 0.1.0
      def initialize(id:, channel:, params: {}, identity: nil, streams: [], session_id: nil)
        check_id!(id)
        check_channel!(channel)
        raise ArgumentError, "subscription params must be a Hash" unless params.is_a?(Hash)
        unless streams.is_a?(Array) && streams.all? { |stream| stream.is_a?(Stream) }
          raise ArgumentError, "subscription streams must be an Array of Streams"
        end

        super(
          id: id,
          channel: channel,
          params: params.dup.freeze,
          identity: identity,
          streams: streams.dup.freeze,
          session_id: session_id
        )
        freeze
      end

      private

      # @api private
      # @since 0.1.0
      def check_id!(id)
        return if id.is_a?(String) && !id.empty?

        raise ArgumentError, "subscription id must be a non-empty String"
      end

      # @api private
      # @since 0.1.0
      def check_channel!(channel)
        return if channel.is_a?(String) && !channel.empty?

        raise ArgumentError, "subscription channel must be a non-empty String"
      end
    end
  end
end
