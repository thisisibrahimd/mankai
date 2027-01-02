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
        names = streams.map(&:name).uniq
        to_subscribe = register_streams(session, names)
        subscribe_backend(session, names, to_subscribe)
      end

      # Stops delivering the named streams to the session, or every stream when names is nil.
      #
      # @api private
      # @since 0.1.0
      def remove(session, names = nil)
        to_unsubscribe = unregister_streams(session, names)
        to_unsubscribe.each do |name|
          @backend.unsubscribe(name, @listener)
          resubscribe_if_active(name)
        end
      end

      # @api private
      # @since 0.1.0
      def start
        @backend.subscribe(CONTROL_STREAM, @listener)
      end

      private

      # @api private
      # @since 0.1.1
      def register_streams(session, names)
        to_subscribe = []
        @mutex.synchronize do
          names.each do |name|
            first = !@streams.key?(name)
            (@streams[name] ||= Set.new) << session
            to_subscribe << name if first
          end
        end
        to_subscribe
      end

      # @api private
      # @since 0.1.1
      def subscribe_backend(session, names, to_subscribe)
        subscribed = []
        to_subscribe.each do |name|
          @backend.subscribe(name, @listener)
          subscribed << name
        end
      rescue StandardError
        rollback_add(session, names, subscribed)
        raise
      end

      # @api private
      # @since 0.1.1
      def rollback_add(session, names, subscribed)
        to_unsubscribe = []
        @mutex.synchronize do
          names.each do |name|
            sessions = @streams[name]
            next unless sessions

            sessions.delete(session)
            next unless sessions.empty?

            @streams.delete(name)
            to_unsubscribe << name if subscribed.include?(name)
          end
        end
        to_unsubscribe.each do |name|
          @backend.unsubscribe(name, @listener)
        rescue StandardError
          nil
        end
      end

      # @api private
      # @since 0.1.1
      def unregister_streams(session, names)
        to_unsubscribe = []
        @mutex.synchronize do
          @streams.slice(*(names || @streams.keys)).each do |name, sessions|
            sessions.delete(session)
            next unless sessions.empty?

            @streams.delete(name)
            to_unsubscribe << name
          end
        end
        to_unsubscribe
      end

      # @api private
      # @since 0.1.1
      def resubscribe_if_active(name)
        active = @mutex.synchronize { @streams.key?(name) }
        @backend.subscribe(name, @listener) if active
      end

      # @api private
      # @since 0.1.0
      def receive(broadcast)
        return control(broadcast) if broadcast.stream == CONTROL_STREAM

        listeners = @mutex.synchronize { Array(@streams[broadcast.stream]&.dup) }
        listeners.each { |session| session.broadcast_received(broadcast) }
      rescue StandardError => exception
        Logging.warn(@logger, "failed to deliver broadcast", stream: broadcast.stream, error: exception.message)
        @instrumenter.instrument(:error, exception: exception)
      end

      # @api private
      # @since 0.1.0
      def control(broadcast)
        data = JSON.parse(broadcast.payload)
        unless data.is_a?(Hash)
          Logging.warn(@logger, "ignored a non-object control message", payload: broadcast.payload.inspect)
          return
        end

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
