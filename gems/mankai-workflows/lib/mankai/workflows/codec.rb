# frozen_string_literal: true

module Mankai
  module Workflows
    # Stateless payload codec utilities for encoding stored workflow payloads (inputs, results,
    # errors, memos, event data, update payloads, and heartbeat details) at rest.
    #
    # Custom codecs are plain Ruby objects implementing thread-safe `#encode(json_string)` and
    # `#decode(encoded_string)` returning UTF-8 Strings. Any adapter error is wrapped in
    # {CodecError} preserving `cause`.
    #
    # @api public
    # @since 0.1.0
    module Codec
      # Default pass-through codec that returns payloads unchanged.
      #
      # @api public
      # @since 0.1.0
      class Identity
        # @param payload [String]
        # @return [String]
        #
        # @api public
        # @since 0.1.0
        def encode(payload)
          payload
        end

        # @param payload [String]
        # @return [String]
        #
        # @api public
        # @since 0.1.0
        def decode(payload)
          payload
        end
      end

      # Shared immutable identity codec instance.
      #
      # @api public
      # @since 0.1.0
      IDENTITY = Identity.new.freeze

      module_function

      # Validates that `codec` is nil or responds to `#encode` and `#decode`.
      #
      # @param codec [Object, nil]
      # @return [Object] the validated codec (or {IDENTITY} when nil)
      # @raise [Mankai::Workflows::ConfigurationError]
      #
      # @api public
      # @since 0.1.0
      def validate!(codec)
        return IDENTITY if codec.nil?
        return codec if codec.respond_to?(:encode) && codec.respond_to?(:decode)

        raise ConfigurationError,
          "config.codec must respond to #encode and #decode, got #{codec.class}"
      end

      # Encodes a serialized JSON string using `codec`, wrapping errors in {CodecError}.
      #
      # @param codec [#encode, nil]
      # @param payload [String, nil]
      # @return [String, nil]
      # @raise [Mankai::Workflows::CodecError]
      #
      # @api private
      # @since 0.1.0
      def encode(codec, payload)
        return nil if payload.nil?
        return payload if codec.nil? || codec.equal?(IDENTITY)

        encoded = codec.encode(payload)
        unless encoded.is_a?(String)
          raise CodecError, "Payload codec #encode must return a String, got #{encoded.class}"
        end

        encoded
      rescue CodecError
        raise
      rescue StandardError => exception
        raise CodecError, "Payload codec #encode failed: #{exception.message}", cause: exception
      end

      # Decodes a stored payload string using `codec`, wrapping errors in {CodecError}.
      #
      # @param codec [#decode, nil]
      # @param payload [String, nil]
      # @return [String, nil]
      # @raise [Mankai::Workflows::CodecError]
      #
      # @api private
      # @since 0.1.0
      def decode(codec, payload)
        return nil if payload.nil?
        return payload if codec.nil? || codec.equal?(IDENTITY)

        decoded = codec.decode(payload)
        unless decoded.is_a?(String)
          raise CodecError, "Payload codec #decode must return a String, got #{decoded.class}"
        end

        decoded
      rescue CodecError
        raise
      rescue StandardError => exception
        raise CodecError, "Payload codec #decode failed: #{exception.message}", cause: exception
      end
    end
  end
end
