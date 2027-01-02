# frozen_string_literal: true

require "dry/system"

module Mankai
  class Cache
    # dry-system provider source that registers a cache as the "cache" component.
    #
    # In a Hanami app:
    #
    #   # config/providers/cache.rb
    #   require "mankai/cache"
    #
    #   Hanami.app.register_provider(:cache, from: :mankai_cache) do
    #     configure do |config|
    #       config.store = Hanami.env?(:test) ? :memory : :file
    #       config.expires_in = 3600
    #     end
    #   end
    #
    # Then `include Deps["cache"]` wherever you need it.
    #
    # @api public
    # @since 0.1.0
    class ProviderSource < Dry::System::Provider::Source
      # @api private
      # @since 0.1.0
      BUILT_IN_STORES = {
        memory: ->(**options) { Stores::Memory.new(**options) },
        file: ->(**options) { Stores::File.new(**options) },
        null: ->(**) { Stores::Null.new }
      }.freeze

      # :memory, :file or :null; a store object; or a factory (responds to call(container)) such
      # as Mankai::Cache::SQL.store(...).
      #
      # @api public
      # @since 0.1.0
      setting :store, default: :memory

      # Keyword options for a built-in store, e.g. {size: 64 * 1024 * 1024} for :memory or
      # {path: "/var/cache/app"} for :file (default: the app's tmp/cache).
      #
      # @api public
      # @since 0.1.0
      setting :store_options, default: {}

      # Prefixed to every key.
      #
      # @api public
      # @since 0.1.0
      setting :namespace, default: nil

      # Default lifetime of entries, in seconds. nil keeps them until the store evicts them.
      #
      # @api public
      # @since 0.1.0
      setting :expires_in, default: nil

      # :json (default), :marshal, or an object with dump and load (see Serializers).
      #
      # @api public
      # @since 0.1.0
      setting :serializer, default: :json

      # Deflate values of at least compress_threshold bytes.
      #
      # @api public
      # @since 0.1.0
      setting :compress, default: true
      # @api public
      # @since 0.1.0
      setting :compress_threshold, default: 1024

      # Maximum decompressed payload size in bytes (guards against decompression bombs).
      #
      # @api public
      # @since 0.2.0
      setting :max_decompressed_size, default: Coder::DEFAULT_MAX_DECOMPRESSED_SIZE

      # @api public
      # @since 0.1.0
      setting :max_key_size, default: DEFAULT_MAX_KEY_SIZE

      # Container key of the dry-monitor notifications bus, used when present.
      #
      # @api public
      # @since 0.1.0
      setting :notifications_key, default: "notifications"

      # Returns the current Time. Override in tests.
      #
      # @api public
      # @since 0.1.0
      setting :clock, default: -> { Time.now }

      # Registers notification events before `start` so subscribers can attach during boot.
      #
      # @api private
      # @since 0.2.0
      def prepare
        @instrumenter = build_instrumenter
      end

      # @api private
      # @since 0.1.0
      def start
        @cache = Cache.new(
          store: build_store,
          namespace: config.namespace,
          expires_in: config.expires_in,
          coder: build_coder,
          max_key_size: config.max_key_size,
          clock: config.clock,
          instrumenter: @instrumenter || build_instrumenter
        )
        register "cache", @cache
      end

      # @api private
      # @since 0.1.0
      def stop
        @cache&.close
      end

      private

      # @api private
      # @since 0.1.0
      def build_coder
        Coder.new(
          serializer: config.serializer,
          compress: config.compress,
          compress_threshold: config.compress_threshold,
          max_decompressed_size: config.max_decompressed_size
        )
      end

      # @api private
      # @since 0.1.0
      def build_instrumenter
        key = config.notifications_key
        Instrumenter.new(target.key?(key) ? target[key] : nil)
      end

      # @api private
      # @since 0.1.0
      def build_store
        store = config.store
        if store.is_a?(Symbol) || store.is_a?(String)
          factory = BUILT_IN_STORES.fetch(store.to_sym) do
            raise ConfigurationError,
              "unknown store #{store.inspect}; use #{BUILT_IN_STORES.keys.inspect}, a store object, " \
              "or a factory such as Mankai::Cache::SQL.store(...)"
          end
          return factory.call(**store_options(store.to_sym))
        end
        return store if store.respond_to?(:read) && store.respond_to?(:write)
        return store.call(target) if store.respond_to?(:call)

        raise ConfigurationError, "store must be a name, a store (responds to read and write) or a factory " \
          "(responds to call)"
      end

      # @api private
      # @since 0.1.0
      def store_options(name)
        options = config.store_options
        return options unless name == :file && (!options.key?(:path) || options[:path].nil?)

        unless defined?(::Hanami.app?) && ::Hanami.app?
          raise ConfigurationError, "the :file store needs a path: set store_options = {path: ...}"
        end

        options.merge(path: ::Hanami.app.root.join("tmp", "cache"))
      end
    end
  end
end
