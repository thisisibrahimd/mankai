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
        @subscribed = Set.new
        @in_flight = Set.new
        @control_subscribed = false
        @mutex = Mutex.new
        @cv = ConditionVariable.new
        @cv_pid = Process.pid
        @listener = ->(broadcast) { receive(broadcast) }
      end

      # @api private
      # @since 0.1.0
      def add(session, streams)
        names = streams.map(&:name).uniq
        added = register_streams(session, names)
        sync_added_streams(session, names, added)
      end

      # Stops delivering the named streams to the session, or every stream when names is nil.
      #
      # @api private
      # @since 0.1.0
      def remove(session, names = nil)
        emptied = unregister_streams(session, names)
        first_error = nil
        emptied.each do |name|
          sync_stream(name, only: :unsubscribe)
        rescue StandardError => exception
          first_error ||= exception
        end
        raise first_error if first_error
      end

      # @api private
      # @since 0.1.0
      def start
        return if @mutex.synchronize { @control_subscribed }

        @backend.subscribe(CONTROL_STREAM, @listener)
        @mutex.synchronize { @control_subscribed = true }
      end

      # @api private
      # @since 0.1.1
      def stop
        subscribed = @mutex.synchronize do
          was = @control_subscribed
          @control_subscribed = false
          was
        end
        @backend.unsubscribe(CONTROL_STREAM, @listener) if subscribed
      end

      private

      # @api private
      # @since 0.1.1
      def register_streams(session, names)
        added = []
        @mutex.synchronize do
          names.each do |name|
            added << name if (@streams[name] ||= Set.new).add?(session)
          end
        end
        added
      end

      # @api private
      # @since 0.1.1
      def sync_added_streams(session, names, added)
        names.each { |name| sync_stream(name) }
      rescue StandardError
        rollback_add(session, added)
        raise
      end

      # @api private
      # @since 0.1.1
      def rollback_add(session, added)
        emptied = unregister_streams(session, added)
        emptied.each do |name|
          sync_stream(name, only: :unsubscribe)
        rescue StandardError
          nil
        end
      end

      # @api private
      # @since 0.1.1
      def unregister_streams(session, names)
        emptied = []
        @mutex.synchronize do
          @streams.slice(*(names || @streams.keys)).each do |name, sessions|
            sessions.delete(session)
            next unless sessions.empty?

            @streams.delete(name)
            emptied << name
          end
        end
        emptied
      end

      # @api private
      # @since 0.1.1
      def sync_stream(name, only: nil)
        loop do
          action = acquire_stream_action(name, only: only)
          return unless action

          perform_stream_action(name, action)
        end
      end

      # @api private
      # @since 0.1.1
      def acquire_stream_action(name, only: nil)
        @mutex.synchronize do
          reset_cv_if_forked
          @cv.wait(@mutex) while @in_flight.include?(name)

          wanted = @streams.key?(name)
          subscribed = @subscribed.include?(name)
          return nil if wanted == subscribed

          action = wanted ? :subscribe : :unsubscribe
          return nil if only && action != only

          @in_flight << name
          action
        end
      end

      # @api private
      # @since 0.1.1
      def perform_stream_action(name, action)
        if action == :subscribe
          @backend.subscribe(name, @listener)
        else
          @backend.unsubscribe(name, @listener)
        end
        complete_stream_action(name, action)
      rescue StandardError
        release_stream_in_flight(name)
        raise
      end

      # @api private
      # @since 0.1.1
      def complete_stream_action(name, action)
        @mutex.synchronize do
          if action == :subscribe
            @subscribed << name
          else
            @subscribed.delete(name)
          end
          @in_flight.delete(name)
          @cv.broadcast
        end
      end

      # @api private
      # @since 0.1.1
      def release_stream_in_flight(name)
        @mutex.synchronize do
          @in_flight.delete(name)
          @cv.broadcast
        end
      end

      # @api private
      # @since 0.1.1
      def reset_cv_if_forked
        return if @cv_pid == Process.pid

        @cv = ConditionVariable.new
        @cv_pid = Process.pid
        @in_flight.clear
      end

      # @api private
      # @since 0.1.0
      def receive(broadcast)
        return control(broadcast) if broadcast.stream == CONTROL_STREAM

        listeners = @mutex.synchronize { Array(@streams[broadcast.stream]&.dup) }
        listeners.each { |session| deliver_to(session, broadcast) }
      rescue StandardError => exception
        report_delivery_error(broadcast.stream, exception)
      end

      # @api private
      # @since 0.1.1
      def deliver_to(session, broadcast)
        session.broadcast_received(broadcast)
      rescue StandardError => exception
        report_delivery_error(broadcast.stream, exception)
      end

      # @api private
      # @since 0.1.1
      def report_delivery_error(stream, exception)
        Logging.warn(@logger, "failed to deliver broadcast", stream: stream, error: exception.message)
        @instrumenter.instrument(:error, exception: exception)
      end

      # @api private
      # @since 0.1.0
      def control(broadcast)
        data = JSON.parse(broadcast.payload)
        unless data.is_a?(Hash)
          Logging.warn(@logger, "ignored a non-object control message", type: data.class.name)
          return
        end

        key = data["disconnect"]
        return unless key.is_a?(String)

        @sessions.for_identity(key).each { |session| close_session(session) }
      rescue JSON::ParserError => exception
        Logging.warn(@logger, "ignored an invalid control message", error: exception.message)
        @instrumenter.instrument(:error, exception: exception)
      end

      # @api private
      # @since 0.1.1
      def close_session(session)
        session.close_requested(CloseCode::UNAUTHORIZED)
      rescue StandardError => exception
        report_delivery_error(CONTROL_STREAM, exception)
      end
    end
  end
end
