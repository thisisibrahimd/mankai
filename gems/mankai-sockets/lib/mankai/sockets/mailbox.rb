# frozen_string_literal: true

module Mankai
  module Sockets
    # A serial queue for one session. Commands run one at a time, in arrival order, on an
    # executor thread. No thread per session is needed.
    #
    # @api private
    # @since 0.1.0
    class Mailbox
      # @api private
      # @since 0.1.0
      def initialize(executor:)
        @executor = executor
        @queue = []
        @mutex = Mutex.new
        @running = false
      end

      # @api private
      # @since 0.1.0
      def post(&block)
        start = false
        @mutex.synchronize do
          @queue << block
          unless @running
            @running = true
            start = true
          end
        end
        @executor.post { drain } if start
      end

      private

      # @api private
      # @since 0.1.0
      def drain
        loop do
          task = next_task
          break unless task

          task.call
        end
      ensure
        reschedule = @mutex.synchronize do
          next false unless @running

          if @queue.empty?
            @running = false
            false
          else
            true
          end
        end
        @executor.post { drain } if reschedule
      end

      # @api private
      # @since 0.1.0
      def next_task
        @mutex.synchronize do
          task = @queue.shift
          @running = false unless task
          task
        end
      end
    end
  end
end
