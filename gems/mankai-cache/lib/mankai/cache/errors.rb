# frozen_string_literal: true

module Mankai
  class Cache
    # Base class for every error raised by mankai-cache and its stores.
    #
    # @api public
    # @since 0.1.0
    class Error < StandardError
    end

    # Raised when the cache or its provider is set up wrongly (e.g. an unknown store name).
    #
    # @api public
    # @since 0.1.0
    class ConfigurationError < Error
    end

    # Raised when a value cannot be turned into a cache key.
    #
    # @api public
    # @since 0.1.0
    class InvalidKeyError < Error
    end
  end
end
