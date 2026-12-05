# frozen_string_literal: true

module Mankai
  module Sockets
    # A fixed pool of threads that run session commands. Errors are reported to the injected
    # callable and never kill a worker.
    #
    # @api private
    # @since 0.1.0
    class Executor
      # @api private
      # @since 0.1.0
      STOP = Object.new.freeze

      # @param threads [Integer]
      # @param on_error [#call] receives an exception raised by a job
      #
      # @api private
      # @since 0.1.0
      def initialize(threads:, on_error:)
        @queue = Queue.new
        @threads = Array.new(threads) { Thread.new { work } }
        @on_error = on_error
      end

      # @api private
      # @since 0.1.0
      def post(&block)
        @queue << block
      end

      # Drains queued jobs, then joins the workers.
      #
      # @param timeout [Numeric] seconds to wait per thread
      #
      # @api private
      # @since 0.1.0
      def shutdown(timeout)
        @threads.length.times { @queue << STOP }
        @threads.each { |thread| thread.join(timeout) }
      end

      private

      # @api private
      # @since 0.1.0
      def work
        loop do
          job = @queue.pop
          break if job.equal?(STOP)

          begin
            job.call
          rescue StandardError => exception
            @on_error.call(exception)
          end
        end
      end
    end
  end
end
