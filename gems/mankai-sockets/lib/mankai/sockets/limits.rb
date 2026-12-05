# frozen_string_literal: true

module Mankai
  module Sockets
    # The size and timing limits a server enforces. Built once by the provider and passed whole,
    # so no list of numbers travels between components.
    #
    # @api public
    # @since 0.1.0
    Limits = Data.define(
      :max_frame_size, :max_payload_size, :max_subscriptions, :max_buffered_bytes,
      :max_connections_per_identity, :hello_timeout, :heartbeat_interval
    )

    # @api private
    # @since 0.1.0
    class Limits
      # @api private
      # @since 0.1.0
      NUMBERS = %i[
        max_frame_size max_payload_size max_subscriptions max_buffered_bytes
        max_connections_per_identity hello_timeout heartbeat_interval
      ].freeze

      # @api public
      # @since 0.1.0
      def initialize(**numbers)
        NUMBERS.each do |name|
          value = numbers.fetch(name)
          raise ArgumentError, "#{name} must be a positive number" unless value.is_a?(Numeric) && value.positive?
        end
        super
        freeze
      end
    end
  end
end
