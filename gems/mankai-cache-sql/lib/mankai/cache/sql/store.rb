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
      # :reek:TooManyMethods { max_methods: 17 }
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

        # Validated immutable configuration for a SQL cache store.
        #
        # @api private
        # @since 0.2.0
        Options = Data.define(:expiry_mode, :expire_every, :clock, :logger, :instrumenter, :on_error) do
          # @api private
          # @since 0.2.0
          # :reek:LongParameterList
          def self.build(expiry:, expiry_batch_size:, max_age:, max_entries:, max_size:, clock:, logger:,
                         instrumenter:, on_error:)
            validate_mode(expiry)
            validate_positive_integer(expiry_batch_size, :expiry_batch_size)
            validate_optional_positive_integer(max_entries, :max_entries)
            validate_optional_positive_integer(max_size, :max_size)
            validate_optional_max_age(max_age)
            validate_callable(clock, :clock)
            validate_optional_callable(on_error, :on_error)

            new(
              expiry_mode: expiry,
              expire_every: [expiry_batch_size / 2, 1].max,
              clock: clock,
              logger: logger,
              instrumenter: instrumenter,
              on_error: on_error
            )
          end

          # @api private
          # @since 0.2.0
          def self.validate_mode(expiry)
            return if EXPIRY_MODES.include?(expiry)

            raise ConfigurationError, "expiry must be one of #{EXPIRY_MODES.inspect}, got #{expiry.inspect}"
          end

          # @api private
          # @since 0.2.0
          # :reek:NilCheck
          def self.validate_optional_positive_integer(value, name)
            validate_positive_integer(value, name) unless value.nil?
          end

          # @api private
          # @since 0.2.0
          def self.validate_positive_integer(value, name)
            return if value.is_a?(Integer) && value.positive?

            raise ConfigurationError, "#{name} must be a positive Integer, got #{value.inspect}"
          end

          # @api private
          # @since 0.2.0
          # :reek:NilCheck
          def self.validate_optional_max_age(value)
            return if value.nil? || (finite_numeric?(value) && value >= 0)

            raise ConfigurationError, "max_age must be a finite non-negative Numeric or nil, got #{value.inspect}"
          end

          # @api private
          # @since 0.2.0
          # :reek:NilCheck
          def self.validate_optional_callable(value, name)
            validate_callable(value, name) unless value.nil?
          end

          # @api private
          # @since 0.2.0
          # :reek:ManualDispatch
          def self.validate_callable(value, name)
            return if value.respond_to?(:call)

            raise ConfigurationError, "#{name} must respond to #call, got #{value.inspect}"
          end

          # @api private
          # @since 0.2.0
          def self.finite_numeric?(value)
            return false unless value.is_a?(Numeric) && value.real?

            float = value.to_f
            float.is_a?(Float) && float.finite?
          rescue StandardError
            false
          end

          # @api private
          # @since 0.2.0
          # :reek:ManualDispatch
          def self.utc_time(value)
            return value.getutc if value.is_a?(Time)
            return value.to_time.getutc if value.respond_to?(:to_time)

            value
          end

          # @api private
          # @since 0.2.0
          # :reek:NilCheck
          def self.coerce_time(now, clock)
            return utc_time(clock.call) if now.nil?
            return now.getutc if now.is_a?(Time)
            return Time.at(now).utc if finite_numeric?(now)

            raise ArgumentError, "now must be a Time, finite Numeric, or nil, got #{now.inspect}"
          end

          # @api private
          # @since 0.2.0
          def report_expiry_error(exception)
            return on_error.call(exception) if on_error

            instrumenter&.instrument(:"sql.error", error: exception, operation: :expiry)
            if logger
              Cache::Logging.error(
                logger, "cache expiry failed",
                tag: "mankai-cache-sql", error: exception.class.name, message: exception.message
              )
            elsif !instrumenter
              $stderr.write("[mankai-cache-sql] cache expiry failed: #{exception.class}: #{exception.message}\n")
            end
          end
        end

        # Coordinates write-counting, fork-safe state reset, and inline/background expiry passes.
        #
        # @api private
        # @since 0.2.0
        class ExpiryScheduler
          # @api private
          # @since 0.2.0
          attr_reader :expiry

          # @api private
          # @since 0.2.0
          def initialize(expiry:, options:)
            @expiry = expiry
            @options = options
            @lock = Mutex.new
            @state = {writes: 0, expiring: nil, pid: Process.pid, closed: false}
          end

          # @api private
          # @since 0.2.0
          def cleanup(now = nil)
            @expiry.call(Options.coerce_time(now, @options.clock))
          end

          # @api private
          # @since 0.2.0
          def record_writes(count)
            due = @lock.synchronize do
              reset_fork_state
              next false if @state[:closed]

              @state[:writes] += count
              next false if @state[:writes] < @options.expire_every

              @state[:writes] = 0
              true
            end
            return unless due

            @options.expiry_mode == :inline ? cleanup : expire_in_background
          end

          # @api private
          # @since 0.2.0
          def close
            thread = @lock.synchronize do
              reset_fork_state
              @state[:closed] = true
              @state[:expiring]
            end
            thread&.join
            nil
          ensure
            @lock.synchronize { @state[:expiring] = nil if thread && @state[:expiring].equal?(thread) }
          end

          private

          # @api private
          # @since 0.2.0
          def expire_in_background
            @lock.synchronize do
              reset_fork_state
              return if @state[:closed] || @state[:expiring]&.alive?

              @state[:expiring] = Thread.new do
                cleanup
              rescue StandardError => exception
                @options.report_expiry_error(exception)
              end
            end
          end

          # @api private
          # @since 0.2.0
          def reset_fork_state
            return if @state[:pid] == Process.pid

            @state[:pid] = Process.pid
            @state[:writes] = 0
            @state[:expiring] = nil
            @state[:closed] = false
          end
        end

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

        # @api private
        # @since 0.2.0
        def self.key_hash(key)
          Digest::SHA256.digest(key).unpack1("q>")
        end

        # @api private
        # @since 0.2.0
        def self.matching_row?(row, key)
          row && row[:key].b == key.b
        end

        # @api private
        # @since 0.2.0
        def self.build_row(key, data, now)
          {
            key_hash: key_hash(key), key: Sequel.blob(key.b), value: Sequel.blob(data.b),
            byte_size: key.bytesize + data.bytesize, created_at: Options.utc_time(now)
          }
        end

        # Rows are deduplicated by key_hash (keeping the last entry) and written in key_hash order,
        # so PostgreSQL ON CONFLICT never sees duplicate target keys and concurrent writes take
        # their locks in the same order.
        #
        # @api private
        # @since 0.2.0
        def self.upsert_rows(db, target, rows)
          deduped = rows.each_with_object({}) { |entry, unique| unique[entry[:key_hash]] = entry }.values
          sorted = deduped.sort_by { |entry| entry[:key_hash] }
          if db.database_type == :mysql
            target.on_duplicate_key_update(:key, :value, :byte_size, :created_at).multi_insert(sorted)
          else
            excluded = %i[key value byte_size created_at].to_h { |column| [column, Sequel[:excluded][column]] }
            target.insert_conflict(target: :key_hash, update: excluded).multi_insert(sorted)
          end
        end

        # @api private
        # @since 0.2.0
        def self.replace_entry(target, entry)
          target.where(key_hash: entry[:key_hash]).update(entry.except(:key_hash))
          true
        end

        # @return [Boolean] false when another process inserted the row first
        #
        # @api private
        # @since 0.2.0
        def self.insert_entry(db, target, entry)
          db.transaction(savepoint: true) { target.insert(entry) }
          true
        rescue Sequel::UniqueConstraintViolation
          false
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
        # :reek:LongParameterList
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
          @options = Options.build(
            expiry: expiry, expiry_batch_size: expiry_batch_size, max_age: max_age, max_entries: max_entries,
            max_size: max_size, clock: clock, logger: logger, instrumenter: instrumenter, on_error: on_error
          )
          @db = db
          @table = self.class.validate_table!(table)
          @expiry = Expiry.new(
            dataset: dataset, max_age: max_age, max_entries: max_entries, max_size: max_size,
            batch_size: expiry_batch_size
          )
          @scheduler = ExpiryScheduler.new(expiry: @expiry, options: @options)
          instrumenter&.register(:"sql.error")
          SQL.warn_about_sqlite_locking(@db, logger: logger)
        end

        # @api public
        # @since 0.1.0
        def read(key)
          row = fetch_matching_row(key, :key, :value)
          String.new(row[:value]).b if row
        end

        # @api public
        # @since 0.1.0
        def read_multi(keys)
          by_hash = keys.to_h { |key| [self.class.key_hash(key), key] }
          dataset.where(key_hash: by_hash.keys).select(:key_hash, :key, :value).each_with_object({}) do |row, found|
            key = by_hash[row[:key_hash]]
            found[key] = String.new(row[:value]).b if key && self.class.matching_row?(row, key)
          end
        end

        # @api public
        # @since 0.1.0
        def write(key, data, expires_at:)
          write_multi({key => data}, expires_at: expires_at)
        end

        # @api public
        # @since 0.1.0
        # :reek:UnusedParameters
        def write_multi(entries, expires_at:)
          return true if entries.empty?

          now = @options.clock.call
          self.class.upsert_rows(db, dataset, entries.map { |key, data| self.class.build_row(key, data, now) })
          @scheduler.record_writes(entries.size)
          true
        end

        # @api public
        # @since 0.1.0
        def delete(key)
          row = fetch_matching_row(key, :id, :key)
          return false unless row

          dataset.where(id: row[:id]).delete.positive?
        end

        # @api public
        # @since 0.1.0
        def delete_multi(keys)
          return 0 if keys.empty?

          by_hash = keys.to_h { |key| [self.class.key_hash(key), key] }
          matching_ids = dataset.where(key_hash: by_hash.keys).select(:id, :key_hash, :key).filter_map do |row|
            key = by_hash[row[:key_hash]]
            row[:id] if key && self.class.matching_row?(row, key)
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
          hash = self.class.key_hash(key)
          in_transaction = db.in_transaction?
          1.upto(UPDATE_ATTEMPTS) do |attempt|
            succeeded = begin
              update_once(hash, key, &)
            rescue Sequel::SerializationFailure
              raise if in_transaction || attempt >= UPDATE_ATTEMPTS

              false
            end
            break if succeeded

            if attempt >= UPDATE_ATTEMPTS
              raise Sequel::SerializationFailure, "failed to update cache key #{key.inspect} after #{attempt} attempts"
            end

            sleep(rand * 0.005 * attempt) unless in_transaction
          end
          @scheduler.record_writes(1)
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
          @scheduler.cleanup(now)
        end

        # Stops future background expiry passes and waits for any running pass to finish.
        #
        # @api public
        # @since 0.1.0
        def close
          @scheduler.close
        end

        # @api private
        # @since 0.1.0
        def dataset
          db[table]
        end

        private

        # @api private
        # @since 0.2.0
        def fetch_matching_row(key, *columns)
          row = dataset.where(key_hash: self.class.key_hash(key)).select(*columns).first
          row if self.class.matching_row?(row, key)
        end

        # @return [Boolean] false when another process inserted the row first
        #
        # @api private
        # @since 0.1.0
        def update_once(hash, key)
          lock_options = db.database_type == :sqlite ? {mode: :immediate} : {}
          db.transaction(**lock_options) do
            existing = dataset.where(key_hash: hash).for_update.select(:key, :value).first
            data, = yield(Store.matching_row?(existing, key) ? String.new(existing[:value]).b : nil)
            entry = Store.build_row(key, data, @options.clock.call)
            existing ? Store.replace_entry(dataset, entry) : Store.insert_entry(db, dataset, entry)
          end
        end
      end
    end
  end
end
