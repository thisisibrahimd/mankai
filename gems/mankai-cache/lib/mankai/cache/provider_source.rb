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
        null: -> { Stores::Null.new }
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
        instrumenter = build_instrumenter
        @instrumenter = instrumenter if instrumenter.notifications
        config.store.prepare(@instrumenter) if @instrumenter && config.store.respond_to?(:prepare)
      end

      # @api private
      # @since 0.1.0
      def start
        validate_config!
        instrumenter = @instrumenter || build_instrumenter
        if @instrumenter.nil? && instrumenter.notifications && config.store.respond_to?(:prepare)
          config.store.prepare(instrumenter)
        end
        coder = build_coder
        store, owns_store = build_store

        cache = build_and_register_cache(store, owns_store, coder, instrumenter)
        @cache = cache
        @owns_store = owns_store
      end

      # @api private
      # @since 0.1.0
      def stop
        @cache.close if @owns_store && @cache&.store.respond_to?(:close)
      ensure
        @cache = nil
        @owns_store = false
      end

      private

      # @api private
      # @since 0.2.0
      def validate_config!
        validate_notifications_key!
        validate_clock!
        validate_max_key_size!
        validate_expires_in!
        validate_store_options!
      end

      # @api private
      # @since 0.2.0
      def validate_notifications_key!
        key = config.notifications_key
        return if key.nil?
        return if (key.is_a?(String) || key.is_a?(Symbol)) && !key.to_s.split(".").empty?

        raise ConfigurationError,
          "notifications_key must be a non-empty String, Symbol, or nil, got #{key.inspect}"
      end

      # @api private
      # @since 0.2.0
      def validate_clock!
        return if config.clock.respond_to?(:call)

        raise ConfigurationError, "clock must respond to #call, got #{config.clock.inspect}"
      end

      # @api private
      # @since 0.2.0
      def validate_max_key_size!
        max = config.max_key_size
        return if max.is_a?(Integer) && max >= MIN_MAX_KEY_SIZE

        raise ConfigurationError,
          "max_key_size must be an Integer of at least #{MIN_MAX_KEY_SIZE}, got #{max.inspect}"
      end

      # @api private
      # @since 0.2.0
      def validate_expires_in!
        value = config.expires_in
        return if value.nil? || finite_numeric?(value)

        raise ConfigurationError, "expires_in must be a finite real Numeric or nil, got #{value.inspect}"
      end

      # @api private
      # @since 0.2.0
      def finite_numeric?(value)
        return false unless value.is_a?(Numeric) && value.real? && value.respond_to?(:to_f)

        float = value.to_f
        float.is_a?(Float) && float.finite?
      rescue StandardError
        false
      end

      # @api private
      # @since 0.2.0
      def validate_store_options!
        options = config.store_options
        unless options.is_a?(Hash) && options.keys.all?(Symbol)
          raise ConfigurationError, "store_options must be a Hash with Symbol keys, got #{options.inspect}"
        end
      end

      # @api private
      # @since 0.2.0
      def build_and_register_cache(store, owns_store, coder, instrumenter)
        cache = Cache.new(
          store: store,
          namespace: config.namespace,
          expires_in: config.expires_in,
          coder: coder,
          max_key_size: config.max_key_size,
          clock: config.clock,
          instrumenter: instrumenter
        )
        register "cache", cache
        cache
      rescue StandardError
        store.close if owns_store && store.respond_to?(:close)
        raise
      end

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
        validate_notifications_key!
        key = config.notifications_key
        return Instrumenter::NULL if key.nil?

        Instrumenter.new(target.key?(key) ? target[key] : nil)
      end

      # @api private
      # @since 0.1.0
      def build_store
        store = config.store
        if store.is_a?(Symbol) || store.is_a?(String)
          return [instantiate_built_in_store(store), true]
        end
        return [store, false] if store.respond_to?(:read) && store.respond_to?(:write)
        return [instantiate_factory_store(store), true] if store.respond_to?(:call)

        raise ConfigurationError, "store must be a name, a store (responds to read and write) or a factory " \
          "(responds to call)"
      end

      # @api private
      # @since 0.2.0
      def instantiate_built_in_store(store)
        name = store.to_sym
        factory = BUILT_IN_STORES.fetch(name) do
          raise ConfigurationError,
            "unknown store #{store.inspect}; use #{BUILT_IN_STORES.keys.inspect}, a store object, " \
            "or a factory such as Mankai::Cache::SQL.store(...)"
        end
        factory.call(**store_options(name))
      rescue ArgumentError, TypeError => exception
        raise ConfigurationError, "invalid store_options for #{name.inspect}: #{exception.message}"
      end

      # @api private
      # @since 0.2.0
      def instantiate_factory_store(factory)
        built = factory.call(target)
        unless built.respond_to?(:read) && built.respond_to?(:write)
          raise ConfigurationError,
            "store factory must return a store (responds to read and write), got #{built.inspect}"
        end

        built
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
