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

        # Maximum seconds to flush queued close frames during shutdown before force-closing.
        #
        # @api private
        # @since 0.1.1
        STOP_FLUSH_TIMEOUT = 0.5

        # @api private
        # @since 0.1.0
        def initialize(on_tick:, clock:, on_error:)
          @selector = NIO::Selector.new
          @requests = Queue.new
          @monitors = {}
          @closing_sockets = []
          @mutex = Mutex.new
          @stopped = false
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
          @thread.join(STOP_FLUSH_TIMEOUT + 1)
        end

        private

        # @api private
        # @since 0.1.0
        def request(kind, socket)
          accepted = @mutex.synchronize do
            next false if @stopped

            @requests << [kind, socket]
            @selector.wakeup
            true
          end
          force_close(socket) if !accepted && kind == :register && socket
        rescue IOError
          force_close(socket) if kind == :register && socket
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
          flush_before_stop
        ensure
          mark_stopped
          close_remaining_sockets
          close_selector
        end

        # @api private
        # @since 0.1.0
        def apply_requests
          until @requests.empty?
            kind, socket = @requests.pop
            case kind
            when :register
              @stopping ? force_close(socket) : register_socket(socket)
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
          deregister(socket, monitor) if monitor
          force_close(socket)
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
          force_close(socket)
        end

        # Drains any queued close frames (such as 1001 going away) for a bounded window so peers
        # receive them before sockets are forcibly closed on shutdown. Switches monitored sockets to
        # write-only interest so readable/EOF sockets never busy-spin select.
        #
        # @api private
        # @since 0.1.1
        def flush_before_stop
          deadline = monotonic + STOP_FLUSH_TIMEOUT
          loop do
            apply_requests
            prepare_monitors_for_stop
            break if @monitors.empty?

            remaining = deadline - monotonic
            break if remaining <= 0

            @selector.select([remaining, 0.05].min) { |monitor| flush_monitor(monitor) }
          end
        rescue StandardError => exception
          @on_error.call(exception)
        end

        # @api private
        # @since 0.1.1
        def prepare_monitors_for_stop
          @monitors.to_a.each do |socket, monitor|
            if socket.closed? || !socket.buffered?
              deregister(socket, monitor)
              @closing_sockets << socket unless socket.closed?
            else
              monitor.interests = :w
            end
          rescue StandardError => exception
            @on_error.call(exception)
            deregister(socket, monitor)
            force_close(socket)
          end
        end

        # @api private
        # @since 0.1.1
        def flush_monitor(monitor)
          socket = monitor.value
          socket.flush if monitor.writable? && !socket.closed?
          socket.settle(monotonic)
          update(socket, monitor)
        rescue StandardError => exception
          @on_error.call(exception)
          deregister(socket, monitor)
          force_close(socket)
        end

        # @api private
        # @since 0.1.1
        def close_remaining_sockets
          @monitors.to_a.each do |socket, monitor|
            deregister(socket, monitor)
            force_close(socket)
          end
          @closing_sockets.each { |socket| force_close(socket) }
          @closing_sockets.clear
          drain_unregistered_sockets
        end

        # @api private
        # @since 0.1.1
        def drain_unregistered_sockets
          until @requests.empty?
            kind, socket = @requests.pop(true)
            force_close(socket) if kind == :register && socket
          end
        rescue ThreadError
          nil
        end

        # @api private
        # @since 0.1.1
        def force_close(socket)
          if socket.respond_to?(:force_close)
            socket.force_close
          elsif socket.respond_to?(:io)
            io = socket.io
            io.close if io && !io.closed?
          end
        rescue IOError, SystemCallError
          nil
        end

        # @api private
        # @since 0.1.1
        def mark_stopped
          @mutex.synchronize { @stopped = true }
        end

        # @api private
        # @since 0.1.1
        def close_selector
          @mutex.synchronize do
            @stopped = true
            @selector.close unless @selector.closed?
          end
        rescue IOError
          nil
        end

        # Deregisters a closed socket, or watches it for writes while it has bytes to flush.
        #
        # @api private
        # @since 0.1.0
        def update(socket, monitor)
          return deregister(socket, monitor) if socket.closed?

          if @stopping
            if socket.buffered?
              monitor.interests = :w
            else
              deregister(socket, monitor)
              @closing_sockets << socket
            end
          else
            monitor.interests = desired_interests(socket)
          end
        end

        # @api private
        # @since 0.1.1
        def desired_interests(socket)
          reading = !(socket.respond_to?(:read_paused?) && socket.read_paused?)
          writing = socket.buffered?
          return :rw if reading && writing
          return :r if reading
          return :w if writing

          nil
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
