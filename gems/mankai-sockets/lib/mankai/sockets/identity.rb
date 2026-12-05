# frozen_string_literal: true

module Mankai
  module Sockets
    # Who a connection belongs to. The key groups a person's connections so they can be found
    # and disconnected together; the value is the app's own identifier (never sent to a client).
    #
    # @api public
    # @since 0.1.0
    Identity = Data.define(:key, :value) do
      # @api public
      # @since 0.1.0
      def initialize(key:, value: nil)
        raise ArgumentError, "identity key must be a non-empty String" unless key.is_a?(String) && !key.empty?

        super
        freeze
      end
    end
  end
end
