# frozen_string_literal: true

require "nio4r"

module Mankai
  module Sockets
    module Transport
      # One thread watches every connection with NIO::Selector. It never runs app code: reads and
      # writes only move bytes to and from a Socket's buffer.
      #
      # @api private
      # @since 0.1.0
      class Reactor
        # @api private
        # @since 0.1.0
        TICK_SECONDS = 1

        # @api private
        # @since 0.1.0
        def initialize(on_tick:, clock:, on_error:)
          @selector = NIO::Selector.new
          @requests = Queue.new
          @monitors = {}
          @on_tick = on_tick
          @on_error = on_error
          @clock = clock
          @last_tick = monotonic
          @stopping = false
          @thread = Thread.new { run }
        end

        # @api private
        # @since 0.1.0
        def register(socket)
          request(:register, socket)
        end

        # @api private
        # @since 0.1.0
        def want_write(socket)
          request(:write, socket)
        end

        # @api private
        # @since 0.1.0
        def stop
          request(:stop, nil)
          @thread.join(1)
        end

        private

        # @api private
        # @since 0.1.0
        def request(kind, socket)
          @requests << [kind, socket]
          @selector.wakeup
        end

        # @api private
        # @since 0.1.0
        def run
          loop do
            apply_requests
            break if @stopping

            @selector.select(TICK_SECONDS) { |monitor| ready(monitor) }
            tick
          end
        ensure
          @selector.close
        end

        # @api private
        # @since 0.1.0
        def apply_requests
          until @requests.empty?
            kind, socket = @requests.pop
            case kind
            when :register then register_socket(socket)
            when :write then want_write_socket(socket)
            when :stop then @stopping = true
            end
          end
        end

        # @api private
        # @since 0.1.0
        def register_socket(socket)
          monitor = @selector.register(socket.io, :r)
          monitor.value = socket
          @monitors[socket] = monitor
          socket.drain_outbound
          socket.settle(monotonic)
          update(socket, monitor)
        rescue StandardError => exception
          @on_error.call(exception)
        end

        # @api private
        # @since 0.1.0
        def want_write_socket(socket)
          monitor = @monitors[socket]
          return unless monitor

          socket.drain_outbound
          socket.settle(monotonic)
          update(socket, monitor)
        end

        # @api private
        # @since 0.1.0
        def ready(monitor)
          socket = monitor.value
          socket.read_ready if monitor.readable?
          socket.flush if monitor.writable? && !socket.closed?
          socket.settle(monotonic)
          update(socket, monitor)
        rescue StandardError => exception
          @on_error.call(exception)
          deregister(socket, monitor)
        end

        # Deregisters a closed socket, or watches it for writes while it has bytes to flush.
        #
        # @api private
        # @since 0.1.0
        def update(socket, monitor)
          return deregister(socket, monitor) if socket.closed?

          monitor.interests = socket.buffered? ? :rw : :r
        end

        # @api private
        # @since 0.1.0
        def deregister(socket, monitor)
          @selector.deregister(monitor)
          @monitors.delete(socket)
        rescue StandardError => exception
          @on_error.call(exception)
        end

        # @api private
        # @since 0.1.0
        def tick
          now = monotonic
          return if now - @last_tick < TICK_SECONDS

          @last_tick = now
          settle_all(now)
          @on_tick.call(@clock.call)
        rescue StandardError => exception
          @on_error.call(exception)
        end

        # Lets closing sockets time out even when no I/O wakes them.
        #
        # @api private
        # @since 0.1.0
        def settle_all(now)
          @monitors.to_a.each do |socket, monitor|
            socket.settle(now)
            deregister(socket, monitor) if socket.closed?
          rescue StandardError => exception
            @on_error.call(exception)
            deregister(socket, monitor)
          end
        end

        # @api private
        # @since 0.1.0
        def monotonic
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
      end
    end
  end
end
