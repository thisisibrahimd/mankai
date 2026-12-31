# frozen_string_literal: true

module Mankai
  module Jobs
    # Building blocks for backends that run long-lived processes. Backend-neutral: nothing here
    # knows about storage.
    #
    # @api public
    # @since 0.1.0
    module Runtime
      # A sleep that can be cut short from another thread or from a signal handler.
      #
      # Uses a self-pipe, because signal handlers may not take locks (so no Mutex/ConditionVariable).
      #
      # @api public
      # @since 0.1.0
      class Sleeper
        # @api public
        # @since 0.1.0
        def initialize
          @reader, @writer = IO.pipe
        end

        # Sleeps up to `seconds`, returning early if #wake_up is called.
        #
        # @api public
        # @since 0.1.0
        def sleep(seconds)
          return if seconds <= 0

          if @reader.wait_readable(seconds)
            drain
          end
        end

        # Safe to call from a trap handler.
        #
        # @api public
        # @since 0.1.0
        def wake_up
          @writer.write_nonblock(".", exception: false)
        rescue IOError
          nil
        end

        # @api public
        # @since 0.1.0
        def close
          [@reader, @writer].each { |io| io.close unless io.closed? }
        end

        private

        # @api private
        # @since 0.1.0
        def drain
          loop { break if @reader.read_nonblock(512, exception: false).is_a?(Symbol) }
        rescue IOError
          nil
        end
      end

      # A fixed-size pool of threads that run posted blocks and track free capacity.
      #
      # @api public
      # @since 0.1.0
      class ThreadPool
        # @api public
        # @since 0.1.0
        attr_reader :size

        # @api public
        # @since 0.1.0
        def initialize(size, on_idle: nil, on_error: nil)
          raise ArgumentError, "pool size must be positive" unless size.positive?

          @size = size
          @on_idle = on_idle
          @on_error = on_error
          @queue = Thread::Queue.new
          @mutex = Mutex.new
          @available = size
          @threads = Array.new(size) { |index| spawn(index) }
        end

        # @api public
        # @since 0.1.0
        def available_capacity
          @mutex.synchronize { @available }
        end

        # @api public
        # @since 0.1.0
        def idle?
          available_capacity.positive?
        end

        # @api public
        # @since 0.1.0
        def busy?
          available_capacity < size
        end

        # @raise [ArgumentError] if there is no free thread; claim only up to available_capacity
        #
        # @api public
        # @since 0.1.0
        def post(&block)
          @mutex.synchronize do
            raise ArgumentError, "no free thread in pool" unless @available.positive?

            @available -= 1
          end
          @queue << block
        end

        # @api public
        # @since 0.1.0
        def shutdown
          @queue.close
        end

        # @return [Boolean] true if every thread finished within the timeout
        #
        # @api public
        # @since 0.1.0
        def wait_for_termination(timeout)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          @threads.all? do |thread|
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            remaining.positive? && thread.join(remaining)
          end
        end

        # @api public
        # @since 0.1.0
        def kill
          @threads.each(&:kill)
        end

        private

        # @api private
        # @since 0.1.0
        def spawn(index)
          Thread.new do
            Thread.current.name = "mankai-jobs-#{index}"
            while (block = @queue.pop)
              begin
                block.call
              rescue Exception => exception # rubocop:disable Lint/RescueException
                @on_error&.call(exception)
              ensure
                @mutex.synchronize { @available += 1 }
                @on_idle&.call
              end
            end
          end
        end
      end

      # Calls a block every `interval` seconds on its own thread until stopped.
      #
      # @api public
      # @since 0.1.0
      class Timer
        # @api public
        # @since 0.1.0
        def initialize(interval, on_error: nil, &block)
          @interval = interval
          @block = block
          @on_error = on_error
          @sleeper = Sleeper.new
          @mutex = Mutex.new
          @stopped = false
          @thread = nil
        end

        # @api public
        # @since 0.1.0
        def start
          thread = Thread.new do
            Thread.current.name = "mankai-jobs-timer"
            until stopped?
              @sleeper.sleep(@interval)
              break if stopped?

              begin
                @block.call
              rescue StandardError => exception
                @on_error&.call(exception)
              end
            end
          end
          @mutex.synchronize { @thread = thread }
          self
        end

        # @api public
        # @since 0.1.0
        def stop
          thread = @mutex.synchronize do
            @stopped = true
            @thread
          end
          @sleeper.wake_up
          thread&.join(5)
          @sleeper.close
        end

        private

        # @api private
        # @since 0.2.0
        def stopped?
          @mutex.synchronize { @stopped }
        end
      end
    end
  end
end
