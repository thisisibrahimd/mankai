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

      module_function

      # @return [String]
      # @raise [InvalidKeyError]
      #
      # @api public
      # @since 0.1.0
      def expand(key)
        expand_value(key, depth: 0, seen: nil)
      end

      # @return [String, nil] the versions of the key's parts that have one, joined with "/"
      #
      # @api public
      # @since 0.1.0
      def version(key)
        version_value(key, depth: 0, seen: nil)
      end

      # @api private
      # @since 0.2.0
      def expand_value(key, depth:, seen:)
        raise InvalidKeyError, "cache key exceeds maximum nesting depth (#{MAX_DEPTH})" if depth > MAX_DEPTH

        case key
        when String then normalize_string(key)
        when Symbol, Numeric, true, false, nil, Date then normalize_string(key.to_s)
        when Time then key.getutc.strftime("%Y%m%d%H%M%S%6N")
        when Array then expand_array(key, depth: depth, seen: seen)
        when Hash then expand_hash(key, depth: depth, seen: seen)
        else
          return normalize_string(key.cache_key.to_s) if key.respond_to?(:cache_key)

          raise InvalidKeyError, "cannot build a cache key from #{key.class}; give it a #cache_key method or " \
            "pass a String, Symbol, number, Time, Array or Hash"
        end
      end

      # @api private
      # @since 0.2.0
      def version_value(key, depth:, seen:)
        raise InvalidKeyError, "cache key exceeds maximum nesting depth (#{MAX_DEPTH})" if depth > MAX_DEPTH

        case key
        when Array then version_array(key, depth: depth, seen: seen)
        when Hash then version_hash(key, depth: depth, seen: seen)
        else
          raw = key.cache_version if key.respond_to?(:cache_version)
          normalize_string(raw.to_s) unless raw.nil?
        end
      end

      # @api private
      # @since 0.2.0
      def expand_array(array, depth:, seen:)
        with_seen(array, depth: depth, seen: seen) do |next_seen|
          array.map { |part| expand_value(part, depth: depth + 1, seen: next_seen) }.join("/")
        end
      end

      # @api private
      # @since 0.2.0
      def expand_hash(hash, depth:, seen:)
        with_seen(hash, depth: depth, seen: seen) do |next_seen|
          next_depth = depth + 1
          hash.map do |name, value|
            [expand_value(name, depth: next_depth, seen: next_seen),
             expand_value(value, depth: next_depth, seen: next_seen)]
          end.sort_by(&:first).map { |name, value| "#{name}=#{value}" }.join("/")
        end
      end

      # @api private
      # @since 0.2.0
      def version_array(array, depth:, seen:)
        with_seen(array, depth: depth, seen: seen) do |next_seen|
          join_versions(array.filter_map { |part| version_value(part, depth: depth + 1, seen: next_seen) })
        end
      end

      # @api private
      # @since 0.2.0
      def version_hash(hash, depth:, seen:)
        with_seen(hash, depth: depth, seen: seen) do |next_seen|
          next_depth = depth + 1
          sorted = hash.sort_by { |name, _| expand_value(name, depth: next_depth, seen: next_seen) }
          versions = sorted.flat_map do |name, val|
            [version_value(name, depth: next_depth, seen: next_seen),
             version_value(val, depth: next_depth, seen: next_seen)]
          end.compact
          join_versions(versions)
        end
      end

      # @api private
      # @since 0.2.0
      def normalize_string(string)
        if string.encoding == Encoding::UTF_8
          return string if string.valid_encoding?

          raise InvalidKeyError, "cache key string is not valid UTF-8"
        end
        if string.encoding == Encoding::ASCII_8BIT
          return string.encode(Encoding::UTF_8) if string.ascii_only?

          raise InvalidKeyError, "cache key string contains non-ASCII binary bytes"
        end
        raise InvalidKeyError, "cache key string has invalid #{string.encoding} encoding" unless string.valid_encoding?

        string.encode(Encoding::UTF_8)
      rescue EncodingError => exception
        raise InvalidKeyError, "cache key string cannot be encoded as UTF-8: #{exception.message}"
      end

      # @api private
      # @since 0.2.0
      def with_seen(collection, depth:, seen:)
        raise InvalidKeyError, "cache key exceeds maximum nesting depth (#{MAX_DEPTH})" if depth >= MAX_DEPTH

        seen ||= {}.compare_by_identity
        raise InvalidKeyError, "circular reference in cache key" if seen[collection]

        seen[collection] = true
        begin
          yield(seen)
        ensure
          seen.delete(collection)
        end
      end

      # @api private
      # @since 0.2.0
      def join_versions(versions)
        versions.empty? ? nil : versions.join("/")
      end
    end
  end
end
