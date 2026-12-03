# frozen_string_literal: true

module Mankai
  class Cache
    module SQL
      # Deletes the oldest entries, a batch at a time.
      #
      # Entries are deleted in insertion order (by id), so no index on expiry times is needed.
      # From the oldest `batch_size` entries, those older than `max_age` are deleted; when the
      # table is over `max_entries` or `max_size`, all of them are.
      #
      # Counts and sizes are estimates, so that checking them stays cheap on large tables: the
      # entry count is the span of ids, and the size is that count times the average size of the
      # newest 1,000 entries.
      #
      # @api private
      # @since 0.1.0
      class Expiry
        # @api private
        # @since 0.1.0
        SIZE_SAMPLE = 1000

        # @api private
        # @since 0.1.0
        attr_reader :max_age, :max_entries, :max_size, :batch_size

        # @api private
        # @since 0.1.0
        def initialize(dataset:, max_age:, max_entries:, max_size:, batch_size:)
          @dataset = dataset
          @max_age = max_age
          @max_entries = max_entries
          @max_size = max_size
          @batch_size = batch_size
        end

        # @param now [Time]
        # @return [Integer] how many entries were deleted
        #
        # @api private
        # @since 0.1.0
        def call(now)
          ids = @dataset.order(:id).limit(batch_size).select_map(:id)
          return 0 if ids.empty?

          scope = @dataset.where(id: ids)
          unless over_limits?
            return 0 unless max_age

            scope = scope.where(Sequel[:created_at] < now - max_age)
          end
          scope.delete
        end

        # @api private
        # @since 0.1.0
        def over_limits?
          return false unless max_entries || max_size

          entries = estimated_entries
          (max_entries && entries > max_entries) || (max_size && estimated_size(entries) > max_size)
        end

        # @api private
        # @since 0.1.0
        def estimated_entries
          first, last = @dataset.get([Sequel.function(:min, :id).as(:first), Sequel.function(:max, :id).as(:last)])
          last ? last - first + 1 : 0
        end

        # @api private
        # @since 0.1.0
        def estimated_size(entries)
          sample = @dataset.reverse(:id).limit(SIZE_SAMPLE).select(:byte_size)
          average = @dataset.db.from(sample.as(:sample)).avg(:byte_size)
          average ? (average.to_f * entries).to_i : 0
        end
      end
    end
  end
end
