# frozen_string_literal: true

require "base64"
require "json"
require "openssl"
require "rack"
require "dry/monads"

module Mankai
  module Sockets
    # Short-lived tokens for clients that cannot use the app's cookie session. The payload is a
    # signed, URL-safe JSON object; the secret never leaves the server.
    #
    # @api public
    # @since 0.1.0
    class Tokens
      include Dry::Monads[:result]

      # @api private
      # @since 0.1.0
      MIN_SECRET_BYTES = 32

      # @param secret [String] at least 32 bytes; comes from app settings
      # @param clock [#call] returns the current UTC Time
      #
      # @api public
      # @since 0.1.0
      def initialize(secret:, clock: -> { Time.now.utc })
        unless secret.is_a?(String) && secret.bytesize >= MIN_SECRET_BYTES
          raise ConfigurationError,
            "config.token_secret must be a String of at least #{MIN_SECRET_BYTES} bytes"
        end

        @secret = secret
        @clock = clock
      end

      # @param subject [#to_s] the identity the token is issued for, such as a user id. It is
      #   stored as a String, so the authenticator always receives a String subject.
      # @param expires_in [Numeric] lifetime in seconds
      # @return [String] the signed token
      # @raise [ArgumentError] if the subject is nil or empty
      #
      # @api public
      # @since 0.1.0
      def issue(subject, expires_in: 60)
        subject = subject.to_s unless subject.nil?
        raise ArgumentError, "token subject must not be nil or empty" if subject.nil? || subject.empty?

        payload = encode(JSON.generate(sub: subject, exp: (@clock.call.to_i + expires_in)))
        "#{payload}.#{encode(OpenSSL::HMAC.digest("SHA256", @secret, payload))}"
      end

      # @param token [String]
      # @return [Dry::Monads::Result] Success(String subject), Failure(:invalid) or Failure(:expired)
      #
      # @api public
      # @since 0.1.0
      def verify(token)
        return Failure(:invalid) unless valid_token_string?(token)

        payload, signature = token.split(".", 2)
        return Failure(:invalid) unless payload && signature && secure_match?(signature, payload)

        data = JSON.parse(Base64.urlsafe_decode64(payload))
        return Failure(:invalid) unless valid_data?(data)
        return Failure(:expired) if data["exp"] <= @clock.call.to_i

        Success(data.fetch("sub"))
      rescue ArgumentError, JSON::ParserError
        Failure(:invalid)
      end

      # @api private
      # @since 0.1.0
      def valid_data?(data)
        data.is_a?(Hash) && data["sub"].is_a?(String) && data["exp"].is_a?(Numeric)
      end

      private

      # @api private
      # @since 0.1.1
      def valid_token_string?(token)
        token.is_a?(String) && token.valid_encoding? && token.ascii_only?
      end

      # @api private
      # @since 0.1.0
      def encode(bytes)
        Base64.urlsafe_encode64(bytes, padding: false)
      end

      # @api private
      # @since 0.1.0
      def secure_match?(signature, payload)
        expected = encode(OpenSSL::HMAC.digest("SHA256", @secret, payload))
        signature.bytesize == expected.bytesize && Rack::Utils.secure_compare(signature, expected)
      end
    end
  end
end
