# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Sockets
    module Backends
      # An in-process backend for development and tests. Broadcasts reach every listener in this
      # process only. The contract is documented here and checked by the shared backend examples.
      #
      # Backends implement: publish(stream_name, payload) -> Integer, subscribe(stream_name,
      # listener), unsubscribe(stream_name, listener), start, stop. Listeners must not block.
      #
      # @api public
      # @since 0.1.0
      class Memory
        # @api private
        # @since 0.1.0
        def initialize
          @mutex = Mutex.new
          @last_id = 0
          @listeners = {}
        end

        # @api public
        # @since 0.1.0
        def publish(stream_name, payload)
          # Listeners run outside the lock: the hub takes its own lock to deliver, and also calls
          # #subscribe while holding it, so holding ours here could deadlock.
          id, listeners = @mutex.synchronize do
            @last_id += 1
            [@last_id, @listeners.fetch(stream_name, {}).keys]
          end
          message = Broadcast.new(stream: stream_name, id: id, payload: payload)
          listeners.each { |listener| listener.call(message) }
          id
        end

        # @api public
        # @since 0.1.0
        def subscribe(stream_name, listener)
          @mutex.synchronize { (@listeners[stream_name] ||= {})[listener] = true }
        end

        # @api public
        # @since 0.1.0
        def unsubscribe(stream_name, listener)
          @mutex.synchronize do
            listeners = @listeners[stream_name]
            return unless listeners

            listeners.delete(listener)
            @listeners.delete(stream_name) if listeners.empty?
          end
        end

        # @api public
        # @since 0.1.0
        def start
        end

        # @api public
        # @since 0.1.0
        def stop
        end
      end
    end
  end
end
