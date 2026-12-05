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
        when Hash then key.sort_by { |name, _| name.to_s }.map { |name, value| "#{name}=#{expand(value)}" }.join("/")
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
        if key.is_a?(Array)
          versions = key.filter_map { |part| version(part) }
          versions.empty? ? nil : versions.join("/")
        elsif key.respond_to?(:cache_version)
          key.cache_version&.to_s
        end
      end
    end
  end
end
