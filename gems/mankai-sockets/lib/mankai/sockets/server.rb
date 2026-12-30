# frozen_string_literal: true

require "json"

module Mankai
  module Sockets
    # Owns the process's sessions, hub, executor and reactor. Nothing is started until the first
    # connection is adopted, and everything is rebuilt after a fork.
    #
    # @api private
    # @since 0.1.0
    class Server
      # @api private
      # @since 0.1.0
      SHUTDOWN_TIMEOUT = 5

      # @api private
      # @since 0.1.0
      def initialize(backend:, session_dependencies:, limits:, executor_threads:, logger:,
                     instrumenter:, clock:)
        @backend = backend
        @session_dependencies = session_dependencies
        @limits = limits
        @executor_threads = executor_threads
        @logger = logger
        @instrumenter = instrumenter
        @clock = clock
        @pid = nil
        @mutex = Mutex.new
      end

      # @api private
      # @since 0.1.0
      def adopt(io, env)
        ensure_started
        @session_factory.call(io, env)
      end

      # Publishes a control message; works before the server has started, so a job can disconnect
      # someone without serving sockets itself.
      #
      # @api public
      # @since 0.1.0
      def disconnect(identity_key)
        @backend.publish(Hub::CONTROL_STREAM, JSON.generate(disconnect: identity_key))
      end

      # @api public
      # @since 0.1.0
      def running?
        @mutex.synchronize { !@pid.nil? && @pid == Process.pid }
      end

      # @api private
      # @since 0.1.0
      def stop
        @mutex.synchronize do
          return if !@pid.nil? && @pid != Process.pid

          if @pid == Process.pid
            @sessions.each { |session| session.close_requested(CloseCode::GOING_AWAY) }
            @executor.shutdown(SHUTDOWN_TIMEOUT)
            @reactor.stop
            @pid = nil
          end
          @backend.stop
        end
      end

      private

      # @api private
      # @since 0.1.0
      def ensure_started
        @mutex.synchronize do
          next if @pid == Process.pid

          # Objects inherited from a parent process are dropped, never stopped.
          @sessions = Sessions.new
          @hub = Hub.new(backend: @backend, sessions: @sessions, logger: @logger, instrumenter: @instrumenter)
          @executor = Executor.new(threads: @executor_threads, on_error: ->(error) { report(error) })
          @reactor = Transport::Reactor.new(
            on_tick: ->(now) { @sessions.each { |session| session.clock_ticked(now) } },
            clock: @clock,
            on_error: ->(error) { report(error) }
          )
          @session_factory = SessionFactory.new(
            executor: @executor, reactor: @reactor,
            authentication: @session_dependencies.authentication,
            channels: @session_dependencies.channels,
            hub: @hub, sessions: @sessions, limits: @limits,
            instrumenter: @instrumenter, clock: @clock
          )
          @backend.start
          @hub.start
          @pid = Process.pid
          Logging.info(@logger, "server started", pid: @pid)
        end
      end

      # @api private
      # @since 0.1.0
      def report(error)
        @instrumenter.instrument(:error, exception: error)
      end
    end
  end
end
