# frozen_string_literal: true

module Mankai
  module Sockets
    # Value objects for the frames a client may send. `Protocol` builds them after validation;
    # nothing here accepts an unvalidated Hash.
    #
    # @api private
    # @since 0.1.0
    module Frames
      # @api private
      # @since 0.1.0
      def self.sized_string!(value, name, min:, max:)
        return if value.is_a?(String) && value.bytesize.between?(min, max)

        raise ArgumentError, "#{name} must be a String of #{min} to #{max} bytes"
      end

      # @api private
      # @since 0.1.0
      Hello = Data.define(:token)

      # @api private
      # @since 0.1.0
      class Hello
        # @api private
        # @since 0.1.0
        MAX_TOKEN_BYTES = 2048

        # @api private
        # @since 0.1.0
        def initialize(token: nil)
          if !token.nil? && !token.is_a?(String)
            raise ArgumentError, "token must be a String"
          end
          raise ArgumentError, "token is too long" if token&.bytesize.to_i > MAX_TOKEN_BYTES

          super
          freeze
        end
      end

      # @api private
      # @since 0.1.0
      Subscribe = Data.define(:id, :channel, :params)

      # @api private
      # @since 0.1.0
      class Subscribe
        # @api private
        # @since 0.1.0
        def initialize(id:, channel:, params: {})
          Frames.sized_string!(id, "subscription id", min: 1, max: 64)
          Frames.sized_string!(channel, "channel", min: 1, max: 128)
          raise ArgumentError, "params must be a Hash" unless params.is_a?(Hash)

          super(id: id, channel: channel, params: params.dup.freeze)
          freeze
        end
      end

      # @api private
      # @since 0.1.0
      Unsubscribe = Data.define(:id)

      # @api private
      # @since 0.1.0
      class Unsubscribe
        # @api private
        # @since 0.1.0
        def initialize(id:)
          Frames.sized_string!(id, "subscription id", min: 1, max: 64)
          super
          freeze
        end
      end

      # @api private
      # @since 0.1.0
      Action = Data.define(:id, :name, :data, :ref)

      # @api private
      # @since 0.1.0
      class Action
        # @api private
        # @since 0.1.0
        def initialize(id:, name:, data: {}, ref: nil)
          Frames.sized_string!(id, "subscription id", min: 1, max: 64)
          Frames.sized_string!(name, "action name", min: 1, max: 128)
          raise ArgumentError, "action data must be a Hash" unless data.is_a?(Hash)
          if !ref.nil? && !ref.is_a?(String)
            raise ArgumentError, "ref must be a String"
          end

          Frames.sized_string!(ref, "ref", min: 1, max: 64) unless ref.nil?

          super(id: id, name: name, data: data.dup.freeze, ref: ref)
          freeze
        end
      end

      # @api private
      # @since 0.1.0
      Ping = Data.define

      # @api private
      # @since 0.1.0
      class Ping
        # @api private
        # @since 0.1.0
        def initialize
          super
          freeze
        end
      end

      # @api private
      # @since 0.1.0
      Pong = Data.define

      # @api private
      # @since 0.1.0
      class Pong
        # @api private
        # @since 0.1.0
        def initialize
          super
          freeze
        end
      end
    end
  end
end
