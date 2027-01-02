# frozen_string_literal: true

require "monitor"

module Mankai
  class Cache
    module Stores
      # Keeps entries in this process's memory, up to a size limit.
      #
      # When the entries outgrow `size` bytes, the least recently used ones are evicted until they
      # fill three quarters of it. Entries are kept encoded, so changing a value you read never
      # changes the cached copy.
      #
      # Each process has its own copy, so Puma workers do not share entries. Good for
      # development, tests and single-process apps.
      #
      # @api public
      # @since 0.1.0
      class Memory
        include Store

        # A rough per-entry cost, on top of the key and data, for the hash slot and arrays.
        #
        # @api private
        # @since 0.1.0
        ENTRY_OVERHEAD = 120

        # @api public
        # @since 0.1.0
        attr_reader :size

        # @param size [Integer] the most bytes to keep (32 MB by default)
        #
        # @api public
        # @since 0.1.0
        def initialize(size: 32 * 1024 * 1024)
          unless size.is_a?(Integer) && size.positive?
            raise ArgumentError, "size must be a positive Integer, got #{size.inspect}"
          end

          @size = size
          @entries = {}
          @bytes = 0
          @monitor = Monitor.new
        end

        # @return [Integer] bytes currently held
        #
        # @api public
        # @since 0.1.0
        def bytes
          @monitor.synchronize { @bytes }
        end

        # @api public
        # @since 0.1.0
        def read(key)
          @monitor.synchronize do
            item = @entries.delete(key)
            next unless item

            # Reinserting moves the entry to the end: the hash is ordered from least recently used.
            @entries[key] = item
            item.first
          end
        end

        # @api public
        # @since 0.1.0
        def write(key, data, expires_at:)
          expires_at = encode_expiry(expires_at)
          @monitor.synchronize do
            if cost(key, data) > size
              remove(key)
              next false
            end

            put(key, data, expires_at)
            prune if @bytes > size
            true
          end
        end

        # @api public
        # @since 0.1.0
        def delete(key)
          @monitor.synchronize { !remove(key).nil? }
        end

        # @api public
        # @since 0.1.0
        def update(key)
          @monitor.synchronize do
            data, expires_at = yield(read(key))
            write(key, data, expires_at: expires_at)
          end
        end

        # @api public
        # @since 0.1.0
        def clear
          @monitor.synchronize do
            @entries.clear
            @bytes = 0
          end
          true
        end

        # @api public
        # @since 0.1.0
        def cleanup(now)
          @monitor.synchronize do
            expired = @entries.select { |_, (_, expires_at)| expires_at && expires_at <= now }.keys
            expired.each { |key| remove(key) }
            expired.size
          end
        end

        # @return [Integer] how many entries are kept
        #
        # @api public
        # @since 0.1.0
        def count
          @monitor.synchronize { @entries.size }
        end

        private

        # @api private
        # @since 0.1.0
        def put(key, data, expires_at)
          remove(key)
          key = key.dup.freeze
          @entries[key] = [data.dup.freeze, expires_at]
          @bytes += cost(key, data)
        end

        # @api private
        # @since 0.1.0
        def remove(key)
          item = @entries.delete(key)
          @bytes -= cost(key, item.first) if item
          item
        end

        # Evicts the least recently used entries until three quarters of `size` are used, keeping
        # a single entry that fits within `size` intact.
        #
        # @api private
        # @since 0.1.0
        def prune
          target = size * 3 / 4
          remove(@entries.first.first) while @bytes > target && (@entries.size > 1 || @bytes > size)
        end

        # @api private
        # @since 0.1.0
        def cost(key, data)
          key.bytesize + data.bytesize + ENTRY_OVERHEAD
        end

        # @api private
        # @since 0.2.0
        def encode_expiry(expires_at)
          return nil if expires_at.nil?

          float = finite_float(expires_at)
          return float unless float.nil?

          raise ArgumentError, "expires_at must be a finite real Numeric or nil, got #{expires_at.inspect}"
        end

        # @api private
        # @since 0.2.0
        def finite_float(value)
          return unless value.is_a?(Numeric) && value.real? && value.respond_to?(:to_f)

          float = value.to_f
          float if float.is_a?(Float) && float.finite?
        rescue StandardError
          nil
        end
      end
    end
  end
end
