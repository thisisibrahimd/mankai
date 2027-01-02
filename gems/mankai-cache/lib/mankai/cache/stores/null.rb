# frozen_string_literal: true

module Mankai
  class Cache
    module Stores
      # Keeps nothing: every read misses, and fetch always runs its block. For tests, and for
      # turning caching off without changing code.
      #
      # @api public
      # @since 0.1.0
      class Null
        include Store

        # @api public
        # @since 0.1.0
        def read(_key)
          nil
        end

        # @api public
        # @since 0.1.0
        # :reek:UnusedParameters
        def write(_key, _data, expires_at:)
          true
        end

        # @api public
        # @since 0.1.0
        def delete(_key)
          false
        end

        # @api public
        # @since 0.1.0
        def update(_key)
          yield(nil)
          nil
        end

        # @api public
        # @since 0.1.0
        def clear
          true
        end

        # @api public
        # @since 0.1.0
        def cleanup(_now)
          0
        end
      end
    end
  end
end
