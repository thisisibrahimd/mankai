# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Sockets
    # Turns a handshake and an optional token into an Identity. Authentication happens once,
    # on `hello`, on an executor thread; the app's authenticator may use the request's cookies
    # and session.
    #
    # @api private
    # @since 0.1.0
    class Authentication
      include Dry::Monads[:result]

      # @param authenticator [#call, nil] called with (request, token_subject); nil only with
      #   allow_anonymous
      # @param tokens [Tokens, nil] nil when no token_secret is configured
      # @param allow_anonymous [Boolean]
      #
      # @api private
      # @since 0.1.0
      def initialize(authenticator:, tokens:, allow_anonymous:)
        @authenticator = authenticator
        @tokens = tokens
        @allow_anonymous = allow_anonymous
      end

      # @param request [Rack::Request] the upgrade request
      # @param token [String, nil] the token from `hello`
      # @param session_id [String] used to name anonymous identities
      # @yield [exception] called with an authenticator exception, if any
      # @return [Dry::Monads::Result] Success(Identity) or Failure(CloseCode)
      #
      # @api private
      # @since 0.1.0
      def call(request, token, session_id, &on_error)
        subject = token_subject(token)
        return Failure(CloseCode::UNAUTHORIZED) if token && !subject

        identity = invoke_authenticator(request, subject, &on_error)
        return Failure(CloseCode::UNAUTHORIZED) if identity.equal?(AUTH_ERROR)

        resolve_identity(identity, session_id, &on_error)
      end

      private

      # @api private
      # @since 0.1.1
      AUTH_ERROR = Object.new.freeze
      private_constant :AUTH_ERROR

      # @api private
      # @since 0.1.1
      def invoke_authenticator(request, subject)
        @authenticator&.call(request, subject)
      rescue StandardError => exception
        yield exception if block_given?
        AUTH_ERROR
      end

      # @api private
      # @since 0.1.1
      def resolve_identity(identity, session_id)
        return anonymous(session_id) unless identity
        return Success(identity) if identity.is_a?(Identity)

        if block_given?
          yield ConfigurationError.new(
            "authenticator must return Mankai::Sockets::Identity or nil, got #{identity.class}"
          )
        end
        Failure(CloseCode::UNAUTHORIZED)
      end

      # @api private
      # @since 0.1.0
      def anonymous(session_id)
        return Failure(CloseCode::UNAUTHORIZED) unless @allow_anonymous

        Success(Identity.new(key: "anonymous:#{session_id}", value: nil))
      end

      # @api private
      # @since 0.1.0
      def token_subject(token)
        return nil unless token

        return nil unless @tokens

        result = @tokens.verify(token)
        result.success? ? result.value! : nil
      end
    end
  end
end
