# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Concurrency slots: one row per concurrency key, whose value counts free slots.
      #
      # Every slot expires after the job's concurrency duration, so a lost release (a crashed
      # process) cannot block a key forever; the dispatcher deletes expired rows.
      #
      # @api private
      # @since 0.1.0
      class Semaphores
        # @api private
        # @since 0.1.0
        def initialize(db:, table:, clock:)
          @db = db
          @table = table
          @clock = clock
        end

        # Takes a slot. Call inside a transaction.
        #
        # @return [Integer, nil] the semaphore id the slot was taken from, or nil if none is free
        #
        # @api private
        # @since 0.1.0
        def acquire(key:, limit:, duration:)
          now = utc_now
          expires_at = now + duration
          row = fetch_active_row(key, now)

          unless row
            create(key: key, value: limit, expires_at: expires_at, created_at: now, updated_at: now)
            row = dataset.where(key: key).for_update.first
          end

          row && decrement(row[:id], expires_at, now) ? row[:id] : nil
        end

        # Gives a slot back to the semaphore it was taken from. A no-op if that row expired and was
        # deleted: a semaphore re-created for the same key belongs to other jobs.
        #
        # @api private
        # @since 0.1.0
        def release(id:, limit:, duration:)
          now = utc_now
          dataset.where(id: id).where(Sequel[:value] < limit)
            .update(value: Sequel[:value] + 1, expires_at: now + duration, updated_at: now)
        end

        # @return [Integer] how many expired semaphores were deleted
        #
        # @api private
        # @since 0.1.0
        def delete_expired(batch_size: 500)
          prune_expired(batch_size: batch_size).first
        end

        # Deletes expired semaphores and returns the distinct concurrency keys affected.
        #
        # @return [Array<String>]
        #
        # @api private
        # @since 0.3.0
        def delete_expired_keys(batch_size: 500)
          prune_expired(batch_size: batch_size).last
        end

        private

        # @api private
        # @since 0.3.0
        def fetch_active_row(key, now)
          row = dataset.where(key: key).for_update.first
          return nil unless row

          deleted = dataset.where(id: row[:id]).where(Sequel[:expires_at] < now).delete
          deleted.positive? ? nil : row
        end

        # @api private
        # @since 0.3.0
        def prune_expired(batch_size: 500)
          now = utc_now
          total = 0
          keys = []
          last_id = 0
          loop do
            rows = expired_batch(last_id, now, batch_size)
            break if rows.empty?

            last_id = rows.last[:id]
            deleted = dataset.where(id: rows.map { |row| row[:id] }).where(Sequel[:expires_at] < now).delete
            total += deleted
            keys.concat(rows.map { |row| row[:key] }) if deleted.positive?
          end
          [total, keys.uniq]
        end

        # @api private
        # @since 0.3.0
        def expired_batch(last_id, now, batch_size)
          dataset.where(Sequel[:id] > last_id).where(Sequel[:expires_at] < now)
            .order(:id).limit(batch_size).select(:id, :key).all
        end

        # @api private
        # @since 0.3.0
        def utc_now
          current = @clock.call
          return current.getutc if current.is_a?(Time)
          return current.to_time.getutc if current.respond_to?(:to_time)

          current
        end

        # @api private
        # @since 0.1.0
        def dataset
          @db[@table]
        end

        # @api private
        # @since 0.1.0
        def decrement(id, expires_at, now)
          dataset.where(id: id).where(Sequel[:value] > 0)
            .update(value: Sequel[:value] - 1, expires_at: expires_at, updated_at: now)
            .positive?
        end

        # Creates the key's row unless another transaction already has, without failing.
        #
        # An atomic "insert if absent" takes the row's exclusive lock directly. A plain insert that
        # hits the duplicate would leave MySQL/MariaDB holding a shared lock on the row, and two
        # transactions upgrading those shared locks to FOR UPDATE deadlock each other.
        #
        # @api private
        # @since 0.1.0
        def create(row)
          case @db.database_type
          when :mysql # and MariaDB
            dataset.on_duplicate_key_update(id: Sequel[:id]).insert(row)
          when :postgres
            dataset.insert_conflict(target: :key).insert(row)
          when :sqlite
            dataset.insert_conflict(:ignore).insert(row)
          else
            # A savepoint keeps a unique violation from aborting the caller's transaction.
            begin
              @db.transaction(savepoint: true) { dataset.insert(row) }
            rescue Sequel::UniqueConstraintViolation
              nil
            end
          end
        end
      end
    end
  end
end
