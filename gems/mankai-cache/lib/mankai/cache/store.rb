# frozen_string_literal: true

module Mankai
  class Cache
    # The contract for stores. A store keeps encoded entries (binary strings) under string keys;
    # the cache does everything else (keys, encoding, expiry checks, versions).
    #
    # Every store implements:
    #
    #   read(key)                        -> String or nil
    #   write(key, data, expires_at:)    -> true; expires_at is seconds since the epoch, or nil.
    #                                       Stores may use it to evict, but need not: the cache
    #                                       checks expiry when it reads.
    #   delete(key)                      -> whether there was an entry
    #   update(key) { |data| ... }       -> atomically yields the current data (or nil) and
    #                                       writes the [data, expires_at] the block returns
    #   clear                            -> deletes every entry
    #   cleanup(now)                     -> deletes entries expired at `now` (seconds since the
    #                                       epoch), where the store keeps them until asked
    #
    # Including this module gives one-at-a-time versions of read_multi, write_multi and
    # delete_multi, and a close that does nothing; override them where the store can do better.
    #
    # @api public
    # @since 0.1.0
    module Store
      # @return [Hash{String => String}] data by key, for the keys found
      #
      # @api public
      # @since 0.1.0
      def read_multi(keys)
        keys.each_with_object({}) do |key, found|
          data = read(key)
          found[key] = data if data
        end
      end

      # @param entries [Hash{String => String}] data by key
      #
      # @api public
      # @since 0.1.0
      def write_multi(entries, expires_at:)
        entries.each { |key, data| write(key, data, expires_at: expires_at) }
        true
      end

      # @return [Integer] how many entries were deleted
      #
      # @api public
      # @since 0.1.0
      def delete_multi(keys)
        keys.count { |key| delete(key) }
      end

      # @api public
      # @since 0.1.0
      def close
      end
    end
  end
end
