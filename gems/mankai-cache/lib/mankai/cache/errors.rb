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

    # Raised when an operation requires a specific cached value type (e.g. an Integer for
    # #increment/#decrement) and finds another type stored under that key.
    #
    # @api public
    # @since 0.2.0
    class InvalidValueError < Error
    end

    # Raised when the serializer cannot turn a value into bytes, e.g. :marshal and a ROM struct.
    # Cache plain data instead (such as `struct.to_h`), or configure a serializer that can.
    #
    # @api public
    # @since 0.1.0
    class SerializationError < Error
    end
  end
end
