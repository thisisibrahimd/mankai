# frozen_string_literal: true

module Mankai
  module ID
    # Base class for every error raised by mankai-id.
    #
    # @api public
    # @since 0.1.0
    class Error < StandardError
    end

    # Raised when an id type is declared with an invalid prefix or delimiter.
    #
    # @api public
    # @since 0.1.0
    class ConfigurationError < Error
    end

    # Raised when a ULID would leave the 128 bits it can represent, such as when the random part
    # of a monotonic generator overflows within one millisecond.
    #
    # @api public
    # @since 0.1.0
    class OverflowError < Error
    end

    # Raised when a value that must be a valid id is not one, such as the input to binary
    # conversion.
    #
    # @api public
    # @since 0.1.0
    class InvalidIdError < Error
    end
  end
end
