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
      def initialize(executor:, high_water: nil, low_water: nil, on_high_water: nil, on_low_water: nil)
        @executor = executor
        @high_water = high_water
        @low_water = low_water || (high_water ? high_water / 2 : nil)
        @on_high_water = on_high_water
        @on_low_water = on_low_water
        @queue = []
        @queued_bytes = 0
        @paused = false
        @mutex = Mutex.new
        @running = false
      end

      # @api private
      # @since 0.1.0
      def post(bytes: 0, &block)
        enqueue(bytes: bytes, max_bytes: nil, block: block)
      end

      # Enqueues a task only if queued bytes would remain within max_bytes. Returns true when
      # accepted and false when rejected due to backpressure.
      #
      # @param bytes [Integer]
      # @param max_bytes [Integer]
      # @return [Boolean]
      #
      # @api private
      # @since 0.1.1
      def post_bounded(bytes:, max_bytes:, &block)
        enqueue(bytes: bytes, max_bytes: max_bytes, block: block)
      end

      # @return [Boolean]
      #
      # @api private
      # @since 0.1.1
      def paused?
        @mutex.synchronize { @paused }
      end

      # @return [Integer]
      #
      # @api private
      # @since 0.1.1
      def queued_bytes
        @mutex.synchronize { @queued_bytes }
      end

      private

      # @api private
      # @since 0.1.1
      def enqueue(bytes:, max_bytes:, block:)
        accepted, pause, start = @mutex.synchronize { push_entry(bytes: bytes, max_bytes: max_bytes, block: block) }
        return false unless accepted

        begin
          @on_high_water&.call if pause
        ensure
          schedule_drain if start
        end
        true
      end

      # @api private
      # @since 0.1.1
      def push_entry(bytes:, max_bytes:, block:)
        return [false, false, false] if max_bytes && @queued_bytes + bytes > max_bytes

        @queue << [block, bytes]
        @queued_bytes += bytes
        pause = crossed_high_water?
        start = claim_drain
        [true, pause, start]
      end

      # @api private
      # @since 0.1.1
      def crossed_high_water?
        return false if !@high_water || @paused || @queued_bytes < @high_water

        @paused = true
      end

      # @api private
      # @since 0.1.1
      def claim_drain
        return false if @running

        @running = true
      end

      # @api private
      # @since 0.1.1
      def schedule_drain
        posted = false
        @executor.post { drain }
        posted = true
      ensure
        @mutex.synchronize { @running = false } unless posted
      end

      # @api private
      # @since 0.1.0
      def drain
        completed = false
        loop do
          task, resumed = next_task
          unless task
            completed = true
            break
          end

          run_task(task, resumed)
        end
      ensure
        recover_after_error unless completed
      end

      # @api private
      # @since 0.1.1
      def run_task(task, resumed)
        task.call
      ensure
        @on_low_water&.call if resumed
      end

      # @api private
      # @since 0.1.1
      def recover_after_error
        reschedule = @mutex.synchronize do
          if @queue.empty?
            @running = false
            false
          else
            true
          end
        end
        schedule_drain if reschedule
      end

      # @api private
      # @since 0.1.0
      def next_task
        @mutex.synchronize do
          entry = @queue.shift
          unless entry
            @running = false
            next [nil, false]
          end

          block, bytes = entry
          @queued_bytes -= bytes
          resumed = crossed_low_water?
          [block, resumed]
        end
      end

      # @api private
      # @since 0.1.1
      def crossed_low_water?
        return false unless @paused && @low_water && @queued_bytes <= @low_water

        @paused = false
        true
      end
    end
  end
end
