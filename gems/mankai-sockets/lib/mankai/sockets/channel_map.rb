# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Sockets
    # Maps the public channel names clients may use to container keys. There is no discovery:
    # every reachable channel is listed in the app's config.
    #
    # @api private
    # @since 0.1.0
    class ChannelMap
      include Dry::Monads[:result]

      # @api private
      # @since 0.1.0
      NAME = /\A[a-z0-9_:-]{1,128}\z/
      # @api private
      # @since 0.1.0
      SLICE_KEY = /\A(?:(?<slice>[a-z0-9_]+):)?(?<key>.+)\z/

      # @param map [Hash{String => String}] public name to container key
      # @param container [Object] the app container
      #
      # @api private
      # @since 0.1.0
      def initialize(map, container:)
        raise ConfigurationError, "config.channels must be a non-empty Hash" if !map.is_a?(Hash) || map.empty?

        @container = container
        @map = map.to_h do |name, key|
          validate_entry!(name, key)
          [name, key]
        end.freeze
      end

      # Resolves the component on every call, so code reloading is picked up.
      #
      # @return [Dry::Monads::Result] Success(channel) or Failure(:unknown_channel)
      #
      # @api private
      # @since 0.1.0
      def fetch(name)
        key = @map[name]
        return Failure(:unknown_channel) unless key

        component = resolve(key)
        return Failure(:unknown_channel) unless component.is_a?(Channel)

        Success(component)
      rescue StandardError
        Failure(:unknown_channel)
      end

      private

      # @api private
      # @since 0.1.0
      def validate_entry!(name, key)
        unless name.is_a?(String) && NAME.match?(name)
          raise ConfigurationError, "channel name #{name.inspect} must match #{NAME.inspect}"
        end
        unless key.is_a?(String) && SLICE_KEY.match?(key)
          raise ConfigurationError, "channel key #{key.inspect} for #{name.inspect} is not a container key"
        end
        return if registered?(key)

        raise ConfigurationError, "channel key #{key.inspect} for #{name.inspect} is not registered"
      end

      # Checks a key without building the component where possible: building a channel at boot
      # would also build its dependencies, which may include this provider's own components
      # (a channel that injects an operation that injects "sockets.broadcaster").
      #
      # @api private
      # @since 0.1.0
      def registered?(key)
        match = SLICE_KEY.match(key)
        container = target(match[:slice])
        return true if container.respond_to?(:registered?) && container.registered?(match[:key])
        return true if component_file?(container, match[:key])

        container.key?(match[:key])
      rescue ConfigurationError
        false
      rescue StandardError => exception
        raise ConfigurationError, "channel key #{key.inspect} could not be loaded: " \
          "#{exception.class}: #{exception.message}"
      end

      # @api private
      # @since 0.1.0
      def component_file?(container, key)
        container = container.container if !container.respond_to?(:component_dirs) && container.respond_to?(:container)
        return false unless container.respond_to?(:component_dirs)

        container.component_dirs.any? { |dir| dir.component_for_key(key) }
      end

      # @api private
      # @since 0.1.0
      def resolve(key)
        match = SLICE_KEY.match(key)
        target(match[:slice])[match[:key]]
      end

      # @api private
      # @since 0.1.0
      def target(slice)
        return @container unless slice

        registry = slices
        raise ConfigurationError, "channel key #{slice.inspect} needs a container with slices" unless registry

        registry[slice.to_sym] || raise(ConfigurationError, "slice #{slice.inspect} is not registered")
      end

      # A Hanami provider's target is the slice's dry-system container, which has no slices, so
      # fall back to the Hanami app's slice registry.
      #
      # @api private
      # @since 0.1.0
      def slices
        return @container.slices if @container.respond_to?(:slices)

        ::Hanami.app.slices if defined?(::Hanami) && ::Hanami.respond_to?(:app?) && ::Hanami.app?
      end
    end
  end
end
