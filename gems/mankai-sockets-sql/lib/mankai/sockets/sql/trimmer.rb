# frozen_string_literal: true

module Mankai
  module Sockets
    module SQL
      # Deletes the oldest messages, a batch at a time. In :thread mode a single background
      # thread handles one trim at a time; in :inline mode publishes do the work.
      #
      # @api private
      # @since 0.1.0
      class Trimmer
        # @api private
        # @since 0.1.0
        def initialize(db:, table:, retention:, batch_size:, clock:, instrumenter:, mode: :thread)
          @db = db
          @table = table
          @retention = retention
          @batch_size = batch_size
          @clock = clock
          @instrumenter = instrumenter
          @mode = mode
          @queue = Queue.new
          @thread = nil
        end

        # @api private
        # @since 0.1.0
        def start
          return unless @mode == :thread
          return if @thread

          @thread = Thread.new do
            loop do
              job = @queue.pop
              break if job.nil?

              begin
                job.call
              rescue StandardError => exception
                @instrumenter.instrument(:error, exception: exception)
              end
            end
          end
        end

        # @api private
        # @since 0.1.0
        def call
          if @mode == :inline
            delete_old
          else
            start
            @queue << -> { delete_old }
          end
        end

        # @return [Integer] how many messages were deleted
        #
        # @api private
        # @since 0.1.0
        def delete_old
          cutoff = @clock.call - @retention
          dataset = @db[@table]
          ids = dataset.where { created_at < cutoff }.order(:id).limit(@batch_size).select_map(:id)
          return 0 if ids.empty?

          dataset.where(id: ids).delete
        end

        # @api private
        # @since 0.1.0
        def stop
          return unless @thread

          @queue << nil
          @thread.join
          @thread = nil
        end
      end
    end
  end
end
