# frozen_string_literal: true

module Mankai
  module Sockets
    # Base class for the gem's errors.
    #
    # @api public
    # @since 0.1.0
    class Error < StandardError
    end

    # Raised at boot for a missing or invalid setting. The message says which setting is wrong
    # and how to fix it.
    #
    # @api public
    # @since 0.1.0
    class ConfigurationError < Error
    end
  end
end
