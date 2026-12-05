# frozen_string_literal: true

require "json"
require "dry/monads"

module Mankai
  module Sockets
    # The component apps call to publish a broadcast. The stream must be a Stream, not a raw
    # string, so reserved names cannot be published by accident.
    #
    # @api public
    # @since 0.1.0
    class Broadcaster
      include Dry::Monads[:result]

      # @api private
      # @since 0.1.0
      def initialize(backend:, max_payload_size:, instrumenter:)
        @backend = backend
        @max_payload_size = max_payload_size
        @instrumenter = instrumenter
      end

      # @param stream [Stream]
      # @param data [Hash] JSON-serializable payload
      # @return [Dry::Monads::Result] Success(message id) or Failure(:too_large)
      #
      # @api public
      # @since 0.1.0
      def call(stream, data)
        raise ArgumentError, "stream must be a Stream" unless stream.is_a?(Stream)
        raise ArgumentError, "broadcast data must be a Hash" unless data.is_a?(Hash)

        payload = JSON.generate(data)
        return Failure(:too_large) if payload.bytesize > @max_payload_size

        id = @backend.publish(stream.name, payload)
        @instrumenter.instrument(:broadcast, stream: stream.name, bytes: payload.bytesize)
        Success(id)
      end
    end
  end
end
