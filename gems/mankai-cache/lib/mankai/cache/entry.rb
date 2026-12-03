# frozen_string_literal: true

module Mankai
  class Cache
    # A cached value with its expiry (seconds since the epoch, or nil for never) and version.
    #
    # @api private
    # @since 0.1.0
    Entry = Data.define(:value, :expires_at, :version) do
      # @api private
      # @since 0.1.0
      def expired?(now)
        !expires_at.nil? && expires_at <= now
      end
    end
  end
end
