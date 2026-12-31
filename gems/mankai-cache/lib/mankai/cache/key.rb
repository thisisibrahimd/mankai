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
      module_function

      # @return [String]
      # @raise [InvalidKeyError]
      #
      # @api public
      # @since 0.1.0
      def expand(key)
        case key
        when String then key
        when Symbol, Numeric, true, false, nil, Date then key.to_s
        when Time then key.getutc.strftime("%Y%m%d%H%M%S%6N")
        when Array then key.map { |part| expand(part) }.join("/")
        when Hash
          key.map { |name, value| [expand(name), expand(value)] }
            .sort_by(&:first)
            .map { |name, value| "#{name}=#{value}" }
            .join("/")
        else
          return key.cache_key.to_s if key.respond_to?(:cache_key)

          raise InvalidKeyError, "cannot build a cache key from #{key.class}; give it a #cache_key method or " \
            "pass a String, Symbol, number, Time, Array or Hash"
        end
      end

      # @return [String, nil] the versions of the key's parts that have one, joined with "/"
      #
      # @api public
      # @since 0.1.0
      def version(key)
        case key
        when Array
          join_versions(key.filter_map { |part| version(part) })
        when Hash
          versions = key.sort_by { |name, _| expand(name) }
            .flat_map { |name, value| [version(name), version(value)] }
            .compact
          join_versions(versions)
        else
          key.cache_version&.to_s if key.respond_to?(:cache_version)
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
