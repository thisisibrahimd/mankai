# frozen_string_literal: true

require "date"

module Mankai
  class Cache
    # Turns the keys callers pass into strings, and finds their versions.
    #
    # A key can be a String, Symbol, number, boolean, nil, Time or Date; an object that responds
    # to `cache_key`; or an Array or Hash of those. Arrays join their parts with "/", so
    # `["book", 1]` is "book/1". Anything else raises InvalidKeyError rather than falling back to
    # `to_s`, which for most objects includes a memory address and would never hit.
    #
    # An object that also responds to `cache_version` versions the entry: a new version makes
    # the old entry a miss, so the same key can be reused instead of piling up new ones.
    #
    # @api public
    # @since 0.1.0
    module Key
      # @api private
      # @since 0.2.0
      MAX_DEPTH = 64
      private_constant :MAX_DEPTH

      # Stateful traversal helper tracking visited collections to prevent cycles and bound nesting.
      #
      # @api private
      # @since 0.2.0
      class Walker
        # @api private
        # @since 0.2.0
        def initialize
          @seen = {}.compare_by_identity
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def expand(key, depth = 0)
          raise InvalidKeyError, "cache key exceeds maximum nesting depth (#{MAX_DEPTH})" if depth > MAX_DEPTH

          case key
          when String then Key.normalize_string(key)
          when Symbol, Numeric, TrueClass, FalseClass, NilClass, Date then Key.normalize_string(key.to_s)
          when Time then key.getutc.strftime("%Y%m%d%H%M%S%6N")
          when Array then with_seen(key, depth) { expand_array(key, depth + 1) }
          when Hash then with_seen(key, depth) { expand_hash(key, depth + 1) }
          else
            return Key.normalize_string(key.cache_key.to_s) if key.respond_to?(:cache_key)

            raise InvalidKeyError, "cannot build a cache key from #{key.class}; give it a #cache_key method or " \
              "pass a String, Symbol, number, Time, Array or Hash"
          end
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        # :reek:NilCheck
        def version(key, depth = 0)
          raise InvalidKeyError, "cache key exceeds maximum nesting depth (#{MAX_DEPTH})" if depth > MAX_DEPTH

          case key
          when Array then with_seen(key, depth) { version_array(key, depth + 1) }
          when Hash then with_seen(key, depth) { version_hash(key, depth + 1) }
          else
            raw = key.cache_version if key.respond_to?(:cache_version)
            Key.normalize_string(raw.to_s) unless raw.nil?
          end
        end

        private

        # @api private
        # @since 0.2.0
        def expand_array(array, depth)
          array.map { |part| expand(part, depth) }.join("/")
        end

        # @api private
        # @since 0.2.0
        def expand_hash(hash, depth)
          pairs = hash.map { |name, value| [expand(name, depth), expand(value, depth)] }
          pairs.sort_by(&:first).map { |name, value| "#{name}=#{value}" }.join("/")
        end

        # @api private
        # @since 0.2.0
        def version_array(array, depth)
          Key.join_versions(array.filter_map { |part| version(part, depth) })
        end

        # @api private
        # @since 0.2.0
        def version_hash(hash, depth)
          sorted = hash.sort_by { |name, _| expand(name, depth) }
          versions = sorted.flat_map { |name, val| [version(name, depth), version(val, depth)] }.compact
          Key.join_versions(versions)
        end

        # @api private
        # @since 0.2.0
        def with_seen(collection, depth)
          raise InvalidKeyError, "cache key exceeds maximum nesting depth (#{MAX_DEPTH})" if depth >= MAX_DEPTH
          raise InvalidKeyError, "circular reference in cache key" if @seen[collection]

          @seen[collection] = true
          yield
        ensure
          @seen.delete(collection)
        end
      end

      module_function

      # @return [String]
      # @raise [InvalidKeyError]
      #
      # @api public
      # @since 0.1.0
      def expand(key)
        Walker.new.expand(key)
      end

      # @return [String, nil] the versions of the key's parts that have one, joined with "/"
      #
      # @api public
      # @since 0.1.0
      def version(key)
        Walker.new.version(key)
      end

      # @api private
      # @since 0.2.0
      def normalize_string(string)
        encoding = string.encoding
        if encoding == Encoding::UTF_8
          return string if string.valid_encoding?

          raise InvalidKeyError, "cache key string is not valid UTF-8"
        end
        if encoding == Encoding::ASCII_8BIT
          return string.encode(Encoding::UTF_8) if string.ascii_only?

          raise InvalidKeyError, "cache key string contains non-ASCII binary bytes"
        end
        raise InvalidKeyError, "cache key string has invalid #{encoding} encoding" unless string.valid_encoding?

        string.encode(Encoding::UTF_8)
      rescue EncodingError => exception
        raise InvalidKeyError, "cache key string cannot be encoded as UTF-8: #{exception.message}"
      end

      # @api private
      # @since 0.2.0
      def join_versions(versions)
        versions.empty? ? nil : versions.join("/")
      end
    end
  end
end
