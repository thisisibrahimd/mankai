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
          @mutex = Mutex.new
          @queue = Queue.new
          @thread = nil
          @pid = nil
        end

        # Starts the trim thread, or restarts it when it died or belongs to a parent process: a
        # forked child inherits the thread object but not the thread.
        #
        # @api private
        # @since 0.1.0
        def start
          return unless @mode == :thread

          ensure_started
          nil
        end

        # @api private
        # @since 0.1.0
        def call
          if @mode == :inline
            delete_old
          else
            queue = ensure_started
            # One waiting trim is enough: it deletes everything that is old when it runs.
            queue << -> { delete_old } if queue.empty?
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
          thread, queue = @mutex.synchronize do
            next [nil, nil] unless @thread && @pid == Process.pid

            current_thread = @thread
            current_queue = @queue
            @thread = nil
            @pid = nil
            [current_thread, current_queue]
          end
          return unless thread

          queue << nil
          thread.join
        end

        private

        # @api private
        # @since 0.1.0
        def ensure_started
          @mutex.synchronize do
            return @queue if @thread&.alive? && @pid == Process.pid

            # Trims queued in a parent process are its own to run.
            @queue = Queue.new unless @pid == Process.pid
            @pid = Process.pid
            queue = @queue
            @thread = Thread.new { run(queue) }
            queue
          end
        end

        # @api private
        # @since 0.1.0
        def run(queue)
          loop do
            job = queue.pop
            break if job.nil?

            begin
              job.call
            rescue StandardError => exception
              @instrumenter.instrument(:error, exception: exception)
            end
          end
        end
      end
    end
  end
end
