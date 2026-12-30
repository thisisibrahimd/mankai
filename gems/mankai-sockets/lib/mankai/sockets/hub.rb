# frozen_string_literal: true

require "json"

module Mankai
  module Sockets
    # Routes backend broadcasts to the sessions that listen on each stream. It subscribes to the
    # backend once per stream, no matter how many sessions listen on it.
    #
    # @api private
    # @since 0.1.0
    class Hub
      # @api private
      # @since 0.1.0
      CONTROL_STREAM = "mankai.sockets.control"

      # @api private
      # @since 0.1.0
      def initialize(backend:, sessions:, logger: nil, instrumenter: Instrumenter::NULL)
        @backend = backend
        @sessions = sessions
        @logger = logger
        @instrumenter = instrumenter
        @streams = {}
        @mutex = Mutex.new
        @listener = ->(broadcast) { receive(broadcast) }
      end

      # @api private
      # @since 0.1.0
      def add(session, streams)
        @mutex.synchronize do
          streams.each do |stream|
            first = !@streams.key?(stream.name)
            (@streams[stream.name] ||= Set.new) << session
            @backend.subscribe(stream.name, @listener) if first
          end
        end
      end

      # Stops delivering the named streams to the session, or every stream when names is nil.
      #
      # @api private
      # @since 0.1.0
      def remove(session, names = nil)
        @mutex.synchronize do
          @streams.slice(*(names || @streams.keys)).each do |name, sessions|
            sessions.delete(session)
            next unless sessions.empty?

            @streams.delete(name)
            @backend.unsubscribe(name, @listener)
          end
        end
      end

      # @api private
      # @since 0.1.0
      def start
        @backend.subscribe(CONTROL_STREAM, @listener)
      end

      private

      # @api private
      # @since 0.1.0
      def receive(broadcast)
        return control(broadcast) if broadcast.stream == CONTROL_STREAM

        listeners = @mutex.synchronize { Array(@streams[broadcast.stream]&.dup) }
        listeners.each { |session| session.broadcast_received(broadcast) }
      end

      # @api private
      # @since 0.1.0
      def control(broadcast)
        data = JSON.parse(broadcast.payload)
        key = data["disconnect"]
        return unless key.is_a?(String)

        @sessions.for_identity(key).each do |session|
          session.close_requested(CloseCode::UNAUTHORIZED)
        end
      rescue JSON::ParserError => exception
        Logging.warn(@logger, "ignored an invalid control message", error: exception.message)
        @instrumenter.instrument(:error, exception: exception)
      end
    end
  end
end
