# frozen_string_literal: true

require "websocket/driver"

module Mankai
  module Sockets
    module Transport
      # One connection's I/O and frame driver. Any thread may queue outbound commands (`send_text`,
      # `ping`, `close`); only the reactor thread touches `@driver`, flushes, and closes the IO.
      #
      # Closing goes through three steps. Once the socket is closing (either side closed, or the
      # client is too slow), the app writes nothing more. When the buffer has been flushed, the
      # write side is shut down so the peer sees the end of the stream. The IO is closed when the
      # peer closes its side, or after CLOSE_TIMEOUT seconds. A lost connection (EOF or an I/O
      # error) is closed at once.
      #
      # @api private
      # @since 0.1.0
      class Socket
        # @api private
        # @since 0.1.0
        READ_SIZE = 16_384

        # Seconds to wait for the peer to close after the write side is shut down.
        #
        # @api private
        # @since 0.1.0
        CLOSE_TIMEOUT = 5

        # Room past max_buffered_bytes for the close frame (at most 127 bytes) and control
        # frames written while closing.
        #
        # @api private
        # @since 0.1.0
        CLOSING_HEADROOM = 1024

        # @api private
        # @since 0.1.0
        attr_reader :env, :io

        # @api private
        # @since 0.1.0
        def initialize(io:, env:, reactor:, limits:)
          @io = io
          @env = env
          @reactor = reactor
          @limits = limits
          @buffer = +"".b
          @outbound = []
          @outbound_bytes = 0
          @mutex = Mutex.new
          @closed = false
          @closing = false
          @notified = false
          @closing_since = nil
          @write_shut_down = false
          @driver = WebSocket::Driver.rack(
            self, protocols: [Protocol::SUBPROTOCOL], max_length: limits.max_frame_size
          )
          @driver.on(:message) { |event| @handler&.text_received(event.data) }
          @driver.on(:close) { |event| mark_closed(event.code) }
          # A protocol error is followed by a close event that carries its code, except when the
          # handshake fails: the driver is then left closing.
          @driver.on(:error) { mark_closed(1006) unless @driver.state == :closed }
        end

        # @api private
        # @since 0.1.0
        def start(handler)
          @handler = handler
          @mutex.synchronize { @outbound << [:start] }
          @reactor.register(self)
        end

        # Called by the frame driver on the reactor thread.
        #
        # @api private
        # @since 0.1.0
        def write(bytes)
          slow = false
          already_closed = false
          @mutex.synchronize do
            if @closed
              already_closed = true
            elsif @closing
              # Only the close frame and control frames follow.
              @buffer << bytes if @buffer.bytesize + bytes.bytesize <= @limits.max_buffered_bytes + CLOSING_HEADROOM
            elsif @buffer.bytesize + bytes.bytesize > @limits.max_buffered_bytes
              @closing = true
              slow = true
            else
              @buffer << bytes
            end
          end
          return if already_closed

          if slow
            @driver.close(CloseCode::SLOW_CONSUMER.reason, CloseCode::SLOW_CONSUMER.code)
            notify(CloseCode::SLOW_CONSUMER.code)
          end
          @reactor.want_write(self)
        end

        # Drains queued outbound commands into `@driver`. Called only on the reactor thread.
        #
        # @api private
        # @since 0.1.0
        def drain_outbound
          loop do
            command = @mutex.synchronize do
              next_command = @outbound.shift
              @outbound_bytes -= outbound_bytes_for(next_command) if next_command
              next_command
            end
            break unless command

            apply_outbound(command)
          end
        end

        # Called by the reactor.
        #
        # @api private
        # @since 0.1.0
        def read_ready
          drain_outbound
          return if read_paused?

          chunk = @io.read_nonblock(READ_SIZE, exception: false)
          return if chunk == :wait_readable
          return lost if chunk.nil?

          @driver.parse(chunk)
        rescue IOError, SystemCallError
          lost
        end

        # Called by the reactor.
        #
        # @api private
        # @since 0.1.0
        def flush
          drain_outbound
          chunk = @mutex.synchronize { @buffer.empty? ? nil : @buffer.byteslice(0, READ_SIZE) }
          return unless chunk

          count = @io.write_nonblock(chunk, exception: false)
          return unless count.is_a?(Integer) && count.positive?

          @mutex.synchronize { @buffer.slice!(0, count) unless @closed }
        rescue IOError, SystemCallError
          lost
        end

        # Advances a closing socket: starts the close deadline as soon as closing begins, shuts
        # down the write side once the buffer is flushed, and closes the IO once CLOSE_TIMEOUT has
        # elapsed even if a stalled peer never drains the buffer. Called by the reactor after I/O,
        # on write requests and on every tick.
        #
        # @param now [Float] monotonic seconds
        #
        # @api private
        # @since 0.1.0
        def settle(now)
          drain_outbound
          return if closed? || !closing?

          @closing_since ||= now
          return close_io if now - @closing_since >= CLOSE_TIMEOUT
          return if buffered? || @write_shut_down

          @write_shut_down = true
          shutdown_write
        end

        # @api private
        # @since 0.1.0
        def buffered?
          @mutex.synchronize { !@buffer.empty? || !@outbound.empty? }
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.1
        def read_paused?
          @handler.respond_to?(:read_paused?) && @handler.read_paused?
        end

        # Wakes the reactor to refresh read/write interests after backpressure changes.
        #
        # @api private
        # @since 0.1.1
        def update_read_interest
          @reactor.want_write(self) unless closed?
        end

        # @api private
        # @since 0.1.0
        def send_text(json)
          enqueue_outbound(:text, json)
        end

        # @api private
        # @since 0.1.0
        def close(close_code)
          queued = @mutex.synchronize do
            next false if @closed || @closing

            @closing = true
            @outbound << [:close, close_code.reason, close_code.code]
            true
          end
          @reactor.want_write(self) if queued
        end

        # @api private
        # @since 0.1.0
        def ping
          enqueue_outbound(:ping)
        end

        # @api private
        # @since 0.1.0
        def closed?
          @mutex.synchronize { @closed }
        end

        # Forcibly closes the underlying IO during reactor shutdown.
        #
        # @api private
        # @since 0.1.1
        def force_close
          close_io
        end

        private

        # Minimum byte cost charged per queued outbound text command (covers WebSocket frame
        # header overhead and prevents 0-byte frames from bypassing max_buffered_bytes).
        #
        # @api private
        # @since 0.1.1
        FRAME_OVERHEAD = 2
        private_constant :FRAME_OVERHEAD

        # @api private
        # @since 0.1.1
        def outbound_bytes_for(command)
          command[0] == :text ? command[1].bytesize + FRAME_OVERHEAD : 0
        end

        # @api private
        # @since 0.1.0
        def enqueue_outbound(*command)
          bytes = outbound_bytes_for(command)
          queued, slow = @mutex.synchronize { queue_outbound_command(command, bytes) }
          notify(CloseCode::SLOW_CONSUMER.code) if slow
          @reactor.want_write(self) if queued
        end

        # @api private
        # @since 0.1.1
        def queue_outbound_command(command, bytes)
          return [false, false] if @closed || @closing
          return [true, fail_slow_consumer_outbound] if outbound_overflow?(bytes)

          @outbound << command
          @outbound_bytes += bytes
          [true, false]
        end

        # @api private
        # @since 0.1.1
        def outbound_overflow?(bytes)
          bytes.positive? && @buffer.bytesize + @outbound_bytes + bytes > @limits.max_buffered_bytes
        end

        # @api private
        # @since 0.1.1
        def fail_slow_consumer_outbound
          @closing = true
          @outbound.keep_if { |queued_command| queued_command[0] == :start }
          @outbound_bytes = 0
          @outbound << [:close, CloseCode::SLOW_CONSUMER.reason, CloseCode::SLOW_CONSUMER.code]
          true
        end

        # @api private
        # @since 0.1.0
        def apply_outbound(command)
          case command[0]
          when :start then @driver.start
          when :text then @driver.text(command[1])
          when :ping then @driver.ping
          when :close then @driver.close(command[1], command[2])
          end
        end

        # @api private
        # @since 0.1.0
        def closing?
          @mutex.synchronize { @closing }
        end

        # @api private
        # @since 0.1.0
        def mark_closed(code)
          @mutex.synchronize { @closing = true }
          notify(code)
          @reactor.want_write(self)
        end

        # Tells the handler once that the connection is closing.
        #
        # @api private
        # @since 0.1.0
        def notify(code)
          first = @mutex.synchronize do
            next false if @notified

            @notified = true
          end
          @handler&.socket_closed(code) if first
        end

        # The peer is gone: nothing more can be read or written.
        #
        # @api private
        # @since 0.1.0
        def lost
          mark_closed(1006)
          close_io
        end

        # @api private
        # @since 0.1.0
        def shutdown_write
          return close_io unless @io.respond_to?(:close_write)

          @io.close_write
        rescue IOError, SystemCallError
          close_io
        end

        # @api private
        # @since 0.1.0
        def close_io
          should_close = @mutex.synchronize do
            next false if @closed

            @closed = true
            @buffer.clear
            @outbound.clear
            @outbound_bytes = 0
            true
          end
          return unless should_close

          @io.close unless @io.closed?
        rescue IOError, SystemCallError
          nil
        end
      end
    end
  end
end
