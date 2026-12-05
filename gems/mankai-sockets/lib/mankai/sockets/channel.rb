# frozen_string_literal: true

require "dry/monads"
require "dry/schema"

module Mankai
  module Sockets
    # Base class for app channels. A channel is a stateless container component: it checks its
    # input, chooses the streams to listen on, and returns Results. Business logic belongs in an
    # operation the channel calls.
    #
    # @api public
    # @since 0.1.0
    class Channel
      include Dry::Monads[:result]

      class << self
        # Declares the schema for subscription params, once, when the class loads. Without it,
        # params must be empty.
        #
        # @api public
        # @since 0.1.0
        def params(&block)
          @params_schema = Dry::Schema.Params(&block)
        end

        # @api private
        # @since 0.1.0
        def params_schema
          return @params_schema if instance_variable_defined?(:@params_schema) && @params_schema

          superclass.respond_to?(:params_schema) ? superclass.params_schema : nil
        end
      end

      # Called when a client subscribes. Must be overridden.
      #
      # @param subscription [Subscription]
      # @return [Dry::Monads::Result] Success(streams: [...], data: optional Hash) or Failure(reason)
      #
      # @api public
      # @since 0.1.0
      def subscribe(subscription)
        raise NotImplementedError, "#{self.class} must implement #subscribe"
      end

      # Called for each `action` frame. Apps dispatch on `message.name` themselves.
      #
      # @param subscription [Subscription]
      # @param message [Message]
      # @return [Dry::Monads::Result] Success() or Success(data: Hash), or Failure(reason)
      #
      # @api public
      # @since 0.1.0
      def receive(subscription, message)
        Failure(:unknown_action)
      end

      # Called when a subscription goes away. The return value is ignored.
      #
      # @api public
      # @since 0.1.0
      def unsubscribe(subscription)
      end

      # Validates params against the declared schema (or requires an empty Hash).
      #
      # @return [Dry::Monads::Result] Success(symbol-keyed Hash) or Failure(:invalid_params)
      #
      # @api private
      # @since 0.1.0
      def validate_params(hash)
        schema = self.class.params_schema
        return Failure(:invalid_params) if !schema && !hash.empty?
        return Success(hash) unless schema

        result = schema.call(hash)
        result.success? ? Success(result.to_h) : Failure(:invalid_params)
      end
    end
  end
end
