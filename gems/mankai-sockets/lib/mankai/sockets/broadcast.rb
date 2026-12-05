# frozen_string_literal: true

module Mankai
  module Sockets
    # What a backend delivers to the hub: a stream name, a monotonic id and the payload as JSON.
    #
    # @api public
    # @since 0.1.0
    Broadcast = Data.define(:stream, :id, :payload) do
      # @api public
      # @since 0.1.0
      def initialize(stream:, id:, payload:)
        raise ArgumentError, "broadcast stream must be a non-empty String" unless stream.is_a?(String) && !stream.empty?
        raise ArgumentError, "broadcast id must be an Integer" unless id.is_a?(Integer)
        raise ArgumentError, "broadcast payload must be a String" unless payload.is_a?(String)

        super
        freeze
      end
    end
  end
end
