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
        ensure_started.call(io, env)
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
        sessions, executor, reactor = detach_owned
        stop_components(sessions, executor, reactor) if sessions
      ensure
        @backend.stop
      end

      private

      # @api private
      # @since 0.1.0
      def ensure_started
        @mutex.synchronize do
          next @session_factory if @pid == Process.pid

          start_components
        end
      end

      # @api private
      # @since 0.1.1
      def start_components
        # Objects inherited from a parent process are dropped, never stopped.
        sessions = Sessions.new
        hub = Hub.new(backend: @backend, sessions: sessions, logger: @logger, instrumenter: @instrumenter)
        backend_started = false
        executor = nil
        reactor = nil

        @backend.start
        backend_started = true
        hub.start
        executor = Executor.new(threads: @executor_threads, on_error: ->(error) { report(error) })
        reactor = build_reactor(sessions)

        @sessions = sessions
        @hub = hub
        @executor = executor
        @reactor = reactor
        @session_factory = build_session_factory(sessions, hub, executor, reactor)
        @pid = Process.pid
        Logging.info(@logger, "server started", pid: @pid)
        @session_factory
      rescue StandardError
        cleanup_failed_start(executor, reactor, backend_started)
        raise
      end

      # @api private
      # @since 0.1.1
      def build_reactor(sessions)
        Transport::Reactor.new(
          on_tick: ->(now) { sessions.each { |session| session.clock_ticked(now) } },
          clock: @clock,
          on_error: ->(error) { report(error) }
        )
      end

      # @api private
      # @since 0.1.1
      def build_session_factory(sessions, hub, executor, reactor)
        SessionFactory.new(
          executor: executor, reactor: reactor,
          authentication: @session_dependencies.authentication,
          channels: @session_dependencies.channels,
          hub: hub, sessions: sessions, limits: @limits,
          instrumenter: @instrumenter, clock: @clock
        )
      end

      # @api private
      # @since 0.1.1
      def cleanup_failed_start(executor, reactor, backend_started)
        safely { executor&.shutdown(SHUTDOWN_TIMEOUT) }
        safely { reactor&.stop }
        safely { @backend.stop } if backend_started
      end

      # @api private
      # @since 0.1.1
      def safely
        yield
      rescue StandardError
        nil
      end

      # @api private
      # @since 0.1.1
      def detach_owned
        @mutex.synchronize do
          owned = @pid == Process.pid ? [@sessions, @executor, @reactor] : nil
          @sessions = nil
          @hub = nil
          @executor = nil
          @reactor = nil
          @session_factory = nil
          @pid = nil
          owned
        end
      end

      # @api private
      # @since 0.1.1
      def stop_components(sessions, executor, reactor)
        sessions.each { |session| session.close_requested(CloseCode::GOING_AWAY) }
      ensure
        begin
          executor.shutdown(SHUTDOWN_TIMEOUT)
        ensure
          reactor.stop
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
