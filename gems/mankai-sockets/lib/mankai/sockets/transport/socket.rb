# frozen_string_literal: true

require "websocket/driver"

module Mankai
  module Sockets
    module Transport
      # One connection's I/O and frame driver. Any thread may queue bytes with #write; only the
      # reactor reads and flushes them.
      #
      # @api private
      # @since 0.1.0
      class Socket
        # @api private
        # @since 0.1.0
        READ_SIZE = 16_384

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
          @mutex = Mutex.new
          @closed = false
          @closing = false
          @driver = WebSocket::Driver.rack(
            self, protocols: [Protocol::SUBPROTOCOL], max_length: limits.max_frame_size
          )
          @driver.on(:message) { |event| @handler&.text_received(event.data) }
          @driver.on(:close) { |event| mark_closed(event.code) }
          @driver.on(:error) { mark_closed(1006) }
        end

        # @api private
        # @since 0.1.0
        def start(handler)
          @handler = handler
          @reactor.register(self)
          @driver.start
        end

        # Called by the frame driver on any thread.
        #
        # @api private
        # @since 0.1.0
        def write(bytes)
          slow = false
          @mutex.synchronize do
            if @closing
              @buffer << bytes
            elsif @buffer.bytesize + bytes.bytesize > @limits.max_buffered_bytes
              @closing = true
              slow = true
            else
              @buffer << bytes
            end
          end
          @driver.close(CloseCode::SLOW_CONSUMER.reason, CloseCode::SLOW_CONSUMER.code) if slow
          @reactor.want_write(self)
        end

        # @api private
        # @since 0.1.0
        def read_ready
          chunk = @io.read_nonblock(READ_SIZE, exception: false)
          return if chunk == :wait_readable
          return mark_closed(1006) if chunk.nil?

          @driver.parse(chunk)
        rescue IOError, SystemCallError
          mark_closed(1006)
        end

        # @api private
        # @since 0.1.0
        def flush
          written = @mutex.synchronize do
            next 0 if @buffer.empty?

            count = @io.write_nonblock(@buffer, exception: false)
            count.is_a?(Integer) ? @buffer.slice!(0, count).bytesize : 0
          end
          @reactor.want_write(self) if written.positive? && buffered?
          close_io if @closing && !buffered?
        rescue IOError, SystemCallError
          mark_closed(1006)
        end

        # @api private
        # @since 0.1.0
        def buffered?
          @mutex.synchronize { !@buffer.empty? }
        end

        # @api private
        # @since 0.1.0
        def send_text(json)
          @driver.text(json)
        end

        # @api private
        # @since 0.1.0
        def close(close_code)
          @driver.close(close_code.reason, close_code.code)
        end

        # @api private
        # @since 0.1.0
        def ping
          @driver.ping
        end

        # @api private
        # @since 0.1.0
        def closed?
          @closed
        end

        private

        # @api private
        # @since 0.1.0
        def mark_closed(code)
          return if @closed

          @mutex.synchronize { @closing = true }
          @handler&.socket_closed(code)
          @reactor.want_write(self)
        end

        # @api private
        # @since 0.1.0
        def close_io
          return if @closed

          @closed = true
          @io.close unless @io.closed?
          @reactor.want_write(self)
        end
      end
    end
  end
end
