# frozen_string_literal: true

module Mankai
  class Cache
    # How values become bytes.
    #
    # :json (the default) is safe to load from anywhere and round-trips plain JSON data
    # (Strings, Integers, finite Floats, booleans, nil, Arrays, and Hashes — Hash keys come back
    # as Strings). Non-JSON objects raise SerializationError: cache `struct.to_h` instead.
    #
    # :marshal is opt-in and caches Ruby objects whose classes are named constants, but not ROM
    # structs, Procs or IO. Whoever can write to the store can make the app load arbitrary objects:
    # keep the store private to the app when using :marshal.
    #
    # Any object with `dump(value) -> String` and `load(string) -> value` works too.
    #
    # @api public
    # @since 0.1.0
    module Serializers
      # @api private
      # @since 0.1.0
      BUILT_IN = %i[json marshal].freeze

      module_function

      # @api private
      # @since 0.1.0
      # :reek:ManualDispatch
      def resolve(serializer)
        return serializer if serializer.respond_to?(:dump) && serializer.respond_to?(:load)

        case serializer.to_s.to_sym
        when :json then JSON
        when :marshal then Marshal
        else
          raise ConfigurationError,
            "unknown serializer #{serializer.inspect}; use #{BUILT_IN.inspect} or an object with dump and load"
        end
      end
    end
  end
end
