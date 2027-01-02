# frozen_string_literal: true

require "digest"

module Mankai
  class Cache
    module SQL
      # Keeps entries in a SQL table, shared by every process that uses the database.
      #
      # Entries are found by `key_hash`, the first 8 bytes of the key's SHA-256 digest, so the
      # unique index stays small however long keys are; the full key is stored too and checked on
      # read. Writes are upserts.
      #
      # Entries are not deleted when they expire (the cache checks expiry when it reads). Instead,
      # after every `expiry_batch_size / 2` writes an expiry pass deletes a batch of entries, by
      # age and by the table's size (see Expiry). That runs in a background thread by
      # default; `expiry: :inline` runs it in the writing thread instead.
      #
      # An overwritten entry keeps its place in that order, so with `max_entries` or `max_size`
      # a key written long ago and overwritten since may be deleted before newer keys.
      #
      # @api public
      # @since 0.1.0
      class Store
        include Cache::Store

        # Strict SQL identifier pattern for cache table names.
        #
        # @api private
        # @since 0.2.0
        TABLE_PATTERN = /\A[a-z_][a-z0-9_]*\z/

        # @api public
        # @since 0.1.0
        DEFAULT_TABLE = :cache_entries

        # @api private
        # @since 0.1.0
        EXPIRY_MODES = %i[thread inline].freeze

        # How many times #update runs its transaction when the database aborts it as a deadlock
        # or serialization failure (MySQL and MariaDB do when two first increments of a key race).
        #
        # @api private
        # @since 0.1.0
        UPDATE_ATTEMPTS = 10

        # Validates that a table name is a safe SQL identifier.
        #
        # @return [Symbol]
        # @raise [ConfigurationError]
        #
        # @api private
        # @since 0.2.0
        def self.validate_table!(table)
          unless table.is_a?(String) || table.is_a?(Symbol)
            raise ConfigurationError, "invalid table #{table.inspect}; must match #{TABLE_PATTERN.inspect}"
          end

          name = table.to_s
          if name.encoding.ascii_compatible? && name.valid_encoding? && TABLE_PATTERN.match?(name)
            return name.to_sym
          end

          raise ConfigurationError, "invalid table #{table.inspect}; must match #{TABLE_PATTERN.inspect}"
        end

        # @api public
        # @since 0.1.0
        attr_reader :db, :table, :expiry

        # @param db [Sequel::Database]
        # @param table [Symbol]
        # @param max_age [Numeric, nil] seconds to keep entries (two weeks by default); nil keeps
        #   them until max_entries or max_size needs the room
        # @param max_entries [Integer, nil]
        # @param max_size [Integer, nil] bytes of keys and values
        # @param expiry_batch_size [Integer] how many entries each expiry pass looks at
        # @param expiry [:thread, :inline] where expiry passes run
        # @param clock [#call] returns the current Time
        # @param logger [#error, nil] structured or stdlib logger for background expiry failures
        # @param instrumenter [Instrumenter, nil] publishes `mankai.cache.sql.error` on expiry failure
        # @param on_error [#call, nil] called with errors raised by a background expiry pass
        #
        # @api public
        # @since 0.1.0
        def initialize(
          db:,
          table: DEFAULT_TABLE,
          max_age: 14 * 86_400,
          max_entries: nil,
          max_size: nil,
          expiry_batch_size: 100,
          expiry: :thread,
          clock: -> { Time.now.utc },
          logger: nil,
          instrumenter: nil,
          on_error: nil
        )
          validate_options!(
            expiry: expiry, expiry_batch_size: expiry_batch_size, max_age: max_age,
            max_entries: max_entries, max_size: max_size, clock: clock, on_error: on_error
          )

          @db = db
          @table = self.class.validate_table!(table)
          @expiry = Expiry.new(
            dataset: dataset, max_age: max_age, max_entries: max_entries, max_size: max_size,
            batch_size: expiry_batch_size
          )
          @expiry_mode = expiry
          @expire_every = [expiry_batch_size / 2, 1].max
          @clock = clock
          @logger = logger
          @instrumenter = instrumenter
          @instrumenter&.register(:"sql.error")
          @on_error = on_error
          @writes = 0
          @lock = Mutex.new
          @expiring = nil
          @pid = Process.pid
          @closed = false
          SQL.warn_about_sqlite_locking(@db, logger: @logger)
        end

        # @api public
        # @since 0.1.0
        def read(key)
          row = dataset.where(key_hash: key_hash(key)).select(:key, :value).first
          String.new(row[:value]).b if row && same_key?(row, key)
        end

        # @api public
        # @since 0.1.0
        def read_multi(keys)
          by_hash = keys.to_h { |key| [key_hash(key), key] }
          dataset.where(key_hash: by_hash.keys).select(:key_hash, :key, :value).each_with_object({}) do |row, found|
            key = by_hash[row[:key_hash]]
            found[key] = String.new(row[:value]).b if key && same_key?(row, key)
          end
        end

        # @api public
        # @since 0.1.0
        def write(key, data, expires_at:)
          write_multi({key => data}, expires_at: expires_at)
        end

        # @api public
        # @since 0.1.0
        def write_multi(entries, expires_at:)
          return true if entries.empty?

          now = @clock.call
          upsert(entries.map { |key, data| row(key, data, now) })
          wrote(entries.size)
          true
        end

        # @api public
        # @since 0.1.0
        def delete(key)
          row = dataset.where(key_hash: key_hash(key)).select(:id, :key).first
          return false unless row && same_key?(row, key)

          dataset.where(id: row[:id]).delete.positive?
        end

        # @api public
        # @since 0.1.0
        def delete_multi(keys)
          return 0 if keys.empty?

          by_hash = keys.to_h { |key| [key_hash(key), key] }
          matching_ids = dataset.where(key_hash: by_hash.keys).select(:id, :key_hash, :key).filter_map do |row|
            key = by_hash[row[:key_hash]]
            row[:id] if key && same_key?(row, key)
          end
          return 0 if matching_ids.empty?

          dataset.where(id: matching_ids).delete
        end

        # Locks the entry's row while the block runs. When there is no row yet and another process
        # inserts one first, or the database aborts the transaction as a deadlock, the block runs
        # again with the current data. Inside a caller's transaction a deadlock is raised instead:
        # the database has rolled back the caller's work too.
        #
        # @api public
        # @since 0.1.0
        def update(key, &)
          hash = key_hash(key)
          attempts = 0
          retryable = !db.in_transaction?
          loop do
            attempts += 1
            break if attempt_update(hash, key, attempts, retryable, &)

            if attempts >= UPDATE_ATTEMPTS
              raise Sequel::SerializationFailure, "failed to update cache key #{key.inspect} after #{attempts} attempts"
            end

            sleep(rand * 0.005 * attempts) if retryable
          end
          wrote(1)
        end

        # @api public
        # @since 0.1.0
        def clear
          dataset.delete
          true
        end

        # Runs an expiry pass now (see Expiry). Expired entries are not looked for one by one.
        #
        # @param now [Time, Numeric, nil] timestamp to expire against (defaults to `clock.call`)
        # @return [Integer] how many entries were deleted
        #
        # @api public
        # @since 0.1.0
        def cleanup(now = nil)
          @expiry.call(coerce_time(now))
        end

        # Stops future background expiry passes and waits for any running pass to finish.
        #
        # @api public
        # @since 0.1.0
        def close
          thread = @lock.synchronize do
            reset_fork_state
            @closed = true
            @expiring
          end
          thread&.join
          nil
        ensure
          @lock.synchronize { @expiring = nil if thread && @expiring.equal?(thread) }
        end

        # @api private
        # @since 0.1.0
        def dataset
          db[table]
        end

        private

        # @api private
        # @since 0.2.0
        def attempt_update(hash, key, attempts, retryable, &)
          update_once(hash, key, &)
        rescue Sequel::SerializationFailure
          raise unless retryable && attempts < UPDATE_ATTEMPTS

          false
        end

        # @api private
        # @since 0.1.0
        def key_hash(key)
          Digest::SHA256.digest(key).unpack1("q>")
        end

        # @api private
        # @since 0.1.0
        def same_key?(row, key)
          row[:key].b == key.b
        end

        # @api private
        # @since 0.1.0
        def row(key, data, now)
          {
            key_hash: key_hash(key), key: Sequel.blob(key.b), value: Sequel.blob(data.b),
            byte_size: key.bytesize + data.bytesize, created_at: utc_time(now)
          }
        end

        # @return [Boolean] false when another process inserted the row first
        #
        # @api private
        # @since 0.1.0
        def update_once(hash, key)
          db.transaction(**lock_options) do
            row = dataset.where(key_hash: hash).for_update.select(:key, :value).first
            data, = yield(row && same_key?(row, key) ? String.new(row[:value]).b : nil)
            row ? replace(hash, key, data) : insert(key, data)
          end
        end

        # Rows are deduplicated by key_hash (keeping the last entry) and written in key_hash order,
        # so PostgreSQL ON CONFLICT never sees duplicate target keys and concurrent writes take
        # their locks in the same order.
        #
        # @api private
        # @since 0.1.0
        def upsert(rows)
          deduped = rows.each_with_object({}) { |entry, unique| unique[entry[:key_hash]] = entry }.values
          sorted = deduped.sort_by { |entry| entry[:key_hash] }
          if db.database_type == :mysql
            dataset.on_duplicate_key_update(:key, :value, :byte_size, :created_at).multi_insert(sorted)
          else
            excluded = %i[key value byte_size created_at].to_h { |column| [column, Sequel[:excluded][column]] }
            dataset.insert_conflict(target: :key_hash, update: excluded).multi_insert(sorted)
          end
        end

        # @api private
        # @since 0.1.0
        def replace(hash, key, data)
          dataset.where(key_hash: hash).update(row(key, data, @clock.call).except(:key_hash))
          true
        end

        # @return [Boolean] false when another process inserted the row first
        #
        # @api private
        # @since 0.1.0
        def insert(key, data)
          db.transaction(savepoint: true) { dataset.insert(row(key, data, @clock.call)) }
          true
        rescue Sequel::UniqueConstraintViolation
          false
        end

        # SQLite has no row locks: take the write lock up front, so two increments cannot both
        # read the old value.
        #
        # @api private
        # @since 0.1.0
        def lock_options
          db.database_type == :sqlite ? {mode: :immediate} : {}
        end

        # Counts writes, and starts an expiry pass every `expire_every` of them.
        #
        # @api private
        # @since 0.1.0
        def wrote(count)
          due = @lock.synchronize do
            reset_fork_state
            next false if @closed

            @writes += count
            next false if @writes < @expire_every

            @writes = 0
            true
          end
          return unless due

          @expiry_mode == :inline ? cleanup : expire_in_background
        end

        # @api private
        # @since 0.1.0
        def expire_in_background
          @lock.synchronize do
            reset_fork_state
            return if @closed || @expiring&.alive?

            @expiring = Thread.new do
              cleanup
            rescue StandardError => exception
              report_expiry_error(exception)
            end
          end
        end

        # @api private
        # @since 0.2.0
        def reset_fork_state
          return if @pid == Process.pid

          @pid = Process.pid
          @writes = 0
          @expiring = nil
          @closed = false
        end

        # @api private
        # @since 0.2.0
        def coerce_time(now)
          return utc_time(@clock.call) if now.nil?
          return now.getutc if now.is_a?(Time)
          return Time.at(now).utc if finite_numeric?(now)

          raise ArgumentError, "now must be a Time, finite Numeric, or nil, got #{now.inspect}"
        end

        # @api private
        # @since 0.2.0
        def utc_time(value)
          return value.getutc if value.is_a?(Time)
          return value.to_time.getutc if value.respond_to?(:to_time)

          value
        end

        # @api private
        # @since 0.2.0
        def validate_options!(expiry:, expiry_batch_size:, max_age:, max_entries:, max_size:, clock:, on_error:)
          unless EXPIRY_MODES.include?(expiry)
            raise ConfigurationError, "expiry must be one of #{EXPIRY_MODES.inspect}, got #{expiry.inspect}"
          end

          validate_positive_integer!(expiry_batch_size, :expiry_batch_size)
          validate_positive_integer!(max_entries, :max_entries) unless max_entries.nil?
          validate_positive_integer!(max_size, :max_size) unless max_size.nil?
          validate_max_age!(max_age) unless max_age.nil?
          validate_callable!(clock, :clock)
          validate_callable!(on_error, :on_error) unless on_error.nil?
        end

        # @api private
        # @since 0.2.0
        def validate_positive_integer!(value, name)
          return if value.is_a?(Integer) && value.positive?

          raise ConfigurationError, "#{name} must be a positive Integer, got #{value.inspect}"
        end

        # @api private
        # @since 0.2.0
        def validate_max_age!(value)
          return if finite_numeric?(value) && value >= 0

          raise ConfigurationError, "max_age must be a finite non-negative Numeric or nil, got #{value.inspect}"
        end

        # @api private
        # @since 0.2.0
        def validate_callable!(value, name)
          return if value.respond_to?(:call)

          raise ConfigurationError, "#{name} must respond to #call, got #{value.inspect}"
        end

        # @api private
        # @since 0.2.0
        def finite_numeric?(value)
          return false unless value.is_a?(Numeric) && value.real? && value.respond_to?(:to_f)

          float = value.to_f
          float.is_a?(Float) && float.finite?
        rescue StandardError
          false
        end

        # @api private
        # @since 0.2.0
        def report_expiry_error(exception)
          return @on_error.call(exception) if @on_error

          @instrumenter&.instrument(:"sql.error", error: exception, operation: :expiry)
          if @logger
            Cache::Logging.error(
              @logger, "cache expiry failed",
              tag: "mankai-cache-sql", error: exception.class.name, message: exception.message
            )
          elsif @instrumenter.nil?
            $stderr.write("[mankai-cache-sql] cache expiry failed: #{exception.class}: #{exception.message}\n")
          end
        end
      end
    end
  end
end
