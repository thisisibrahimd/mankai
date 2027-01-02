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

      # Validated store instance paired with whether the provider owns its lifecycle.
      #
      # @api private
      # @since 0.2.0
      BuiltStore = Data.define(:store, :owned) do
        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def close_if_owned
          store.close if owned && store.respond_to?(:close)
        end
      end

      # Validates provider settings before starting the cache component.
      #
      # @api private
      # @since 0.2.0
      module ConfigValidator
        module_function

        # @api private
        # @since 0.2.0
        def validate(config)
          validate_notifications_key(config.notifications_key)
          validate_clock(config.clock)
          validate_max_key_size(config.max_key_size)
          validate_expires_in(config.expires_in)
          validate_store_options(config.store_options)
        end

        # @api private
        # @since 0.2.0
        # :reek:NilCheck
        def validate_notifications_key(key)
          return if key.nil?
          return if (key.is_a?(String) || key.is_a?(Symbol)) && !key.to_s.split(".").empty?

          raise ConfigurationError,
            "notifications_key must be a non-empty String, Symbol, or nil, got #{key.inspect}"
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def validate_clock(clock)
          return if clock.respond_to?(:call)

          raise ConfigurationError, "clock must respond to #call, got #{clock.inspect}"
        end

        # @api private
        # @since 0.2.0
        def validate_max_key_size(max)
          return if max.is_a?(Integer) && max >= MIN_MAX_KEY_SIZE

          raise ConfigurationError,
            "max_key_size must be an Integer of at least #{MIN_MAX_KEY_SIZE}, got #{max.inspect}"
        end

        # @api private
        # @since 0.2.0
        # :reek:NilCheck
        def validate_expires_in(value)
          return if value.nil? || Entry.finite_float(value)

          raise ConfigurationError, "expires_in must be a finite real Numeric or nil, got #{value.inspect}"
        end

        # @api private
        # @since 0.2.0
        def validate_store_options(options)
          return if options.is_a?(Hash) && options.keys.all?(Symbol)

          raise ConfigurationError, "store_options must be a Hash with Symbol keys, got #{options.inspect}"
        end
      end

      # Resolves configured store symbols, instances, or factories into a BuiltStore.
      #
      # @api private
      # @since 0.2.0
      module StoreBuilder
        module_function

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def build(config, target)
          store = config.store
          if store.is_a?(Symbol) || store.is_a?(String)
            return BuiltStore.new(store: instantiate_built_in(store, config.store_options), owned: true)
          end
          return BuiltStore.new(store: store, owned: false) if store.respond_to?(:read) && store.respond_to?(:write)
          return BuiltStore.new(store: instantiate_factory(store, target), owned: true) if store.respond_to?(:call)

          raise ConfigurationError, "store must be a name, a store (responds to read and write) or a factory " \
            "(responds to call)"
        end

        # @api private
        # @since 0.2.0
        def instantiate_built_in(store, options)
          name = store.to_sym
          factory = BUILT_IN_STORES.fetch(name) do
            raise ConfigurationError,
              "unknown store #{store.inspect}; use #{BUILT_IN_STORES.keys.inspect}, a store object, " \
              "or a factory such as Mankai::Cache::SQL.store(...)"
          end
          resolved_options = name == :file ? file_store_options(options) : options
          factory.call(**resolved_options)
        rescue ArgumentError, TypeError => exception
          raise ConfigurationError, "invalid store_options for #{name.inspect}: #{exception.message}"
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def instantiate_factory(factory, target)
          built = factory.call(target)
          unless built.respond_to?(:read) && built.respond_to?(:write)
            raise ConfigurationError,
              "store factory must return a store (responds to read and write), got #{built.inspect}"
          end

          built
        end

        # @api private
        # @since 0.2.0
        # :reek:NilCheck
        def file_store_options(options)
          return options if options.key?(:path) && !options[:path].nil?

          unless defined?(::Hanami.app?) && ::Hanami.app?
            raise ConfigurationError, "the :file store needs a path: set store_options = {path: ...}"
          end

          options.merge(path: ::Hanami.app.root.join("tmp", "cache"))
        end
      end

      # @api private
      # @since 0.2.0
      def initialize(*, **, &)
        super
        @instrumenter = nil
        @cache = nil
        @built_store = nil
      end

      # Registers notification events before `start` so subscribers can attach during boot.
      #
      # @api private
      # @since 0.2.0
      # :reek:ManualDispatch
      def prepare
        instrumenter = build_instrumenter
        @instrumenter = instrumenter if instrumenter.notifications
        config.store.prepare(@instrumenter) if @instrumenter && config.store.respond_to?(:prepare)
      end

      # @api private
      # @since 0.1.0
      # :reek:ManualDispatch
      def start
        ConfigValidator.validate(config)
        instrumenter = @instrumenter || build_instrumenter
        if !@instrumenter && instrumenter.notifications && config.store.respond_to?(:prepare)
          config.store.prepare(instrumenter)
        end
        coder = build_coder
        built = StoreBuilder.build(config, target)

        @cache = build_and_register_cache(built, coder, instrumenter)
        @built_store = built
      end

      # @api private
      # @since 0.1.0
      def stop
        @built_store&.close_if_owned
      ensure
        @cache = nil
        @built_store = nil
      end

      private

      # @api private
      # @since 0.2.0
      def build_and_register_cache(built, coder, instrumenter)
        cache = Cache.new(
          store: built.store,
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
        built.close_if_owned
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
        ConfigValidator.validate_notifications_key(config.notifications_key)
        key = config.notifications_key
        return Instrumenter::NULL unless key

        Instrumenter.new(target.key?(key) ? target[key] : nil)
      end
    end
  end
end
