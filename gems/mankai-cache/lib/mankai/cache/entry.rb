# frozen_string_literal: true

module Mankai
  class Cache
    # A cached value with its expiry (seconds since the epoch, or nil for never) and version.
    #
    # @api private
    # @since 0.1.0
    Entry = Data.define(:value, :expires_at, :version) do
      # @api private
      # @since 0.2.0
      def self.finite_float(value)
        return unless value.is_a?(Numeric) && value.real?

        float = value.to_f
        float if float.is_a?(Float) && float.finite?
      rescue StandardError
        nil
      end

      # @api private
      # @since 0.2.0
      # :reek:NilCheck
      def self.coerce_expiry(expires_at)
        return nil if expires_at.nil?

        float = finite_float(expires_at)
        return float if float

        raise ArgumentError, "expires_at must be a finite real Numeric or nil, got #{expires_at.inspect}"
      end

      # @api private
      # @since 0.1.0
      def expired?(now)
        expires_at ? expires_at <= now : false
      end
    end
  end
end
