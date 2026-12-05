# frozen_string_literal: true

require "json"

module Mankai
  class Cache
    # How values become bytes.
    #
    # :marshal (the default) caches Ruby objects whose classes are named constants, but not ROM
    # structs, Procs or IO (dumping those raises SerializationError: cache `struct.to_h`
    # instead). Whoever can write to the store can make the app load arbitrary objects: keep the
    # store private to the app. :json is safe to load from anywhere, but only round-trips plain
    # data (Hashes come back with String keys).
    #
    # Any object with `dump(value) -> String` and `load(string) -> value` works too.
    #
    # @api public
    # @since 0.1.0
    module Serializers
      # @api private
      # @since 0.1.0
      BUILT_IN = {marshal: "Marshal", json: "JSON"}.freeze

      module_function

      # @api private
      # @since 0.1.0
      def resolve(serializer)
        return serializer if serializer.respond_to?(:dump) && serializer.respond_to?(:load)

        name = BUILT_IN.fetch(serializer.to_s.to_sym) do
          raise ConfigurationError,
            "unknown serializer #{serializer.inspect}; use #{BUILT_IN.keys.inspect} or an object with dump and load"
        end
        const_get(name, false)
      end
    end
  end
end
