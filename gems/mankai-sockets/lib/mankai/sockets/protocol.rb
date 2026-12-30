# frozen_string_literal: true

require "json"
require "dry/monads"
require "dry/schema"

module Mankai
  module Sockets
    # Decodes inbound frames and encodes outbound ones. Pure functions: no state, no app code.
    #
    # @api private
    # @since 0.1.0
    module Protocol
      # @api private
      # @since 0.1.0
      SUBPROTOCOL = "mankai.sockets.v1"

      # @api private
      # @since 0.1.0
      SCHEMAS = {
        "hello" => [
          Dry::Schema.Params do
            optional(:token).filled(:string)
          end,
          Frames::Hello
        ],
        "subscribe" => [
          Dry::Schema.Params do
            required(:id).filled(:string)
            required(:channel).filled(:string)
            optional(:params).value(:hash)
          end,
          Frames::Subscribe
        ],
        "unsubscribe" => [
          Dry::Schema.Params do
            required(:id).filled(:string)
          end,
          Frames::Unsubscribe
        ],
        "action" => [
          Dry::Schema.Params do
            required(:id).filled(:string)
            required(:name).filled(:string)
            optional(:data).value(:hash)
            optional(:ref).filled(:string)
          end,
          Frames::Action
        ],
        "ping" => [Dry::Schema.Params {}, Frames::Ping],
        "pong" => [Dry::Schema.Params {}, Frames::Pong]
      }.freeze

      # Extra keys are rejected explicitly: dry-schema's key validation would also reject the
      # arbitrary keys an app puts in `params` and `data`.
      #
      # @api private
      # @since 0.1.0
      ALLOWED_KEYS = {
        "hello" => %w[type token],
        "subscribe" => %w[type id channel params],
        "unsubscribe" => %w[type id],
        "action" => %w[type id name data ref],
        "ping" => %w[type],
        "pong" => %w[type]
      }.transform_values(&:freeze).freeze

      # @api private
      # @since 0.1.0
      HASH_FIELDS = %i[params data].freeze

      # @api private
      # @since 0.1.0
      OUTBOUND = %w[welcome subscribed rejected message ack error ping pong].freeze

      module_function

      # @param text [String] one inbound frame
      # @return [Dry::Monads::Result] Success(frame) or failure(CloseCode::INVALID_FRAME)
      #
      # @api private
      # @since 0.1.0
      def decode(text)
        parsed = parse(text)
        return failure(CloseCode::INVALID_FRAME) unless parsed

        type = parsed["type"]
        schemas = SCHEMAS[type]
        return failure(CloseCode::INVALID_FRAME) unless schemas && allowed_keys?(type, parsed)

        attributes, hashes = attributes_for(parsed)
        result = schemas[0].call(attributes)
        return failure(CloseCode::INVALID_FRAME) if result.failure?

        success(schemas[1].new(**result.to_h, **hashes))
      rescue ArgumentError
        failure(CloseCode::INVALID_FRAME)
      end

      # @api private
      # @since 0.1.0
      def self.parse(text)
        return nil unless text.is_a?(String) && text.valid_encoding?

        parsed = JSON.parse(text)
        parsed if parsed.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end
      class << self
        private :parse
      end

      # @api private
      # @since 0.1.0
      def self.allowed_keys?(type, parsed)
        (parsed.keys - ALLOWED_KEYS.fetch(type)).empty?
      end
      class << self
        private :allowed_keys?
      end

      # Params and data may hold any keys the app wants, so they are symbolized here instead of
      # going through dry-schema's key validation.
      #
      # @api private
      # @since 0.1.0
      def self.attributes_for(parsed)
        attributes = parsed.except("type")
        hashes = {}
        HASH_FIELDS.each do |field|
          key = field.to_s
          next unless attributes.key?(key)

          value = attributes.delete(key)
          raise ArgumentError, "#{field} must be an object" unless value.is_a?(Hash)

          hashes[field] = value.transform_keys(&:to_sym)
        end
        [attributes, hashes]
      end
      class << self
        private :attributes_for
      end

      # @param type [String] an outbound frame type
      # @return [String] JSON
      # @raise [ArgumentError] for an unknown outbound type (a programming error)
      #
      # @api private
      # @since 0.1.0
      def encode(type, **fields)
        raise ArgumentError, "unknown outbound frame type #{type.inspect}" unless OUTBOUND.include?(type)

        JSON.generate({type: type}.merge(fields))
      end

      # Builds a message frame by splicing the broadcast's JSON payload after `"data":`, so a
      # broadcast to 1,000 subscribers is generated once rather than parsed and regenerated.
      #
      # @return [String] JSON
      #
      # @api private
      # @since 0.1.0
      def encode_message(id:, stream_id:, payload:)
        head = JSON.generate({type: "message", id: id, stream_id: stream_id})
        "#{head.delete_suffix("}")},\"data\":#{payload}}"
      end

      # @api private
      # @since 0.1.0
      def self.failure(code)
        Dry::Monads::Result::Failure.new(code)
      end
      class << self
        private :failure
      end

      # @api private
      # @since 0.1.0
      def self.success(value)
        Dry::Monads::Result::Success.new(value)
      end
      class << self
        private :success
      end
    end
  end
end
