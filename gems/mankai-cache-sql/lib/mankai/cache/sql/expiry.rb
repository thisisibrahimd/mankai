# frozen_string_literal: true

module Mankai
  class Cache
    module SQL
      # Deletes entries a batch at a time, walking the table by id so no index on times is needed.
      #
      # When the table is over `max_entries` or `max_size`, a pass deletes the oldest `batch_size`
      # entries, whatever their age. Otherwise it deletes those older than `max_age` from the next
      # `batch_size` entries after where the previous pass stopped, starting over from the oldest
      # at the end of the table. Overwritten entries keep their id, so a few hot keys among the
      # oldest ids would stop an expiry that always looked at the oldest entries only; walking the
      # table reaches every entry in turn.
      #
      # Counts and sizes are estimates, so that checking them stays cheap on large tables. The
      # newest 1,000 entries are sampled: the entry count is the span of ids times the share of
      # ids in the sample that are in use (upserts and deletes leave unused ids behind), and the
      # size is that count times the sample's average size.
      #
      # @api private
      # @since 0.1.0
      class Expiry
        # Immutable expiry policy limits.
        #
        # @api private
        # @since 0.2.0
        Limits = Data.define(:max_age, :max_entries, :max_size, :batch_size)

        # @api private
        # @since 0.1.0
        SIZE_SAMPLE = 1000

        # @api private
        # @since 0.1.0
        def initialize(dataset:, max_age:, max_entries:, max_size:, batch_size:)
          @dataset = dataset
          @limits = Limits.new(
            max_age: max_age, max_entries: max_entries, max_size: max_size, batch_size: batch_size
          )
          @cursor = 0
          @mutex = Mutex.new
        end

        # @api private
        # @since 0.1.0
        def max_age
          @limits.max_age
        end

        # @api private
        # @since 0.1.0
        def max_entries
          @limits.max_entries
        end

        # @api private
        # @since 0.1.0
        def max_size
          @limits.max_size
        end

        # @api private
        # @since 0.1.0
        def batch_size
          @limits.batch_size
        end

        # @param now [Time]
        # @return [Integer] how many entries were deleted
        #
        # @api private
        # @since 0.1.0
        def call(now)
          if over_limits?
            ids = @dataset.order(:id).limit(batch_size).select_map(:id)
            return ids.empty? ? 0 : @dataset.where(id: ids).delete
          end
          return 0 unless max_age

          ids = next_batch
          return 0 if ids.empty?

          @dataset.where(id: ids).where(Sequel[:created_at] < now - max_age).delete
        end

        # @api private
        # @since 0.1.0
        def over_limits?
          return false unless max_entries || max_size

          entries = estimated_entries
          return true if max_entries && entries > max_entries
          return true if max_size && estimated_size(entries) > max_size

          false
        end

        # @api private
        # @since 0.1.0
        def estimated_entries
          first, last = @dataset.get([Sequel.function(:min, :id).as(:first), Sequel.function(:max, :id).as(:last)])
          return 0 unless first && last

          span = last - first + 1
          return 0 unless span.positive?

          (span * density).ceil
        end

        # @api private
        # @since 0.1.0
        def estimated_size(entries)
          return 0 unless entries.positive?

          average = sample_table.avg(:byte_size)
          average ? (average.to_f * entries).to_i : 0
        end

        # @api private
        # @since 0.2.0
        def self.compute_density(count, sample_min, sample_max)
          return 0.0 unless count && sample_min && sample_max && count.positive?

          span = sample_max - sample_min + 1
          return 0.0 unless span.positive?

          (count.to_f / span).clamp(0.0, 1.0)
        end

        private

        # The ids of the next batch_size entries after the cursor, wrapping to the oldest entries
        # at the end of the table.
        #
        # @api private
        # @since 0.1.0
        def next_batch
          cursor = @mutex.synchronize { @cursor }
          ids = ids_after(cursor)
          ids = ids_after(0) if ids.empty? && cursor.positive?
          next_cursor = ids.size < batch_size ? 0 : ids.last
          @mutex.synchronize { @cursor = next_cursor if @cursor == cursor }
          ids
        end

        # @api private
        # @since 0.1.0
        def ids_after(cursor)
          @dataset.where(Sequel[:id] > cursor).order(:id).limit(batch_size).select_map(:id)
        end

        # The share of ids in use among the newest entries.
        #
        # @api private
        # @since 0.1.0
        def density
          count, sample_min, sample_max = sample_table.get(
            [
              Sequel.function(:count).*.as(:count),
              Sequel.function(:min, :id).as(:sample_min),
              Sequel.function(:max, :id).as(:sample_max)
            ]
          )
          self.class.compute_density(count, sample_min, sample_max)
        end

        # @api private
        # @since 0.1.0
        def sample_table
          sample = @dataset.reverse(:id).limit(SIZE_SAMPLE).select(:id, :byte_size)
          @dataset.db.from(sample.as(:sample))
        end
      end
    end
  end
end
