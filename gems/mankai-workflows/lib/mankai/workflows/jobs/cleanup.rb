# frozen_string_literal: true

require "mankai/jobs"

module Mankai
  module Workflows
    module Jobs
      # Recurring library job (`mankai.workflows.cleanup`) that deletes closed workflow runs past
      # the configured retention period in bounded batches, oldest `run_id` first.
      #
      # @api private
      # @since 0.1.0
      class Cleanup < Mankai::Jobs::Job
        config.queue = DEFAULT_QUEUE
        config.max_attempts = 3

        # Default retention period: 30 days in seconds.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_RETENTION = 30 * 86_400

        # Default batch size per deletion pass.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_BATCH_SIZE = 100

        # @param store [Store]
        # @param retention [Numeric] seconds to keep closed runs
        # @param batch_size [Integer]
        # @param clock [#call]
        #
        # @api private
        # @since 0.1.0
        def initialize(
          store:,
          retention: DEFAULT_RETENTION,
          batch_size: DEFAULT_BATCH_SIZE,
          clock: -> { Time.now.utc }
        )
          super()
          @store = store
          @retention = retention.to_f
          @batch_size = batch_size
          @clock = clock
        end

        # @param batch_size [Integer, nil]
        # @return [Dry::Monads::Result] Success(total_deleted)
        #
        # @api private
        # @since 0.1.0
        def call(batch_size: nil)
          cutoff = @clock.call.getutc - @retention
          size = batch_size || @batch_size
          total = 0

          loop do
            deleted = @store.delete_expired_closed_runs(before: cutoff, batch_size: size)
            total += deleted
            break if deleted < size
          end

          Success(total)
        end
      end
    end
  end
end
