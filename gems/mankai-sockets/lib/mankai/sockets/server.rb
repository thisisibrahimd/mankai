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
        @starting_pid = nil
        @start_cv = ConditionVariable.new
        @cv_pid = Process.pid
        @generation = 0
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
      # @param identity_key [String] non-empty identity key
      # @raise [ArgumentError] if `identity_key` is not a non-empty valid String
      #
      # @api public
      # @since 0.1.0
      def disconnect(identity_key)
        unless identity_key.is_a?(String) && !identity_key.empty? &&
               identity_key.encoding.ascii_compatible? && identity_key.valid_encoding?
          raise ArgumentError, "identity_key must be a non-empty valid String, got #{identity_key.inspect}"
        end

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
        sessions, hub, executor, reactor = detach_owned
        stop_components(sessions, hub, executor, reactor) if sessions
      ensure
        @backend.stop
      end

      private

      # @api private
      # @since 0.1.0
      def ensure_started
        pid = Process.pid
        loop do
          factory, generation = claim_start(pid)
          return factory if factory
          next unless generation

          factory = start_components(pid, generation)
          return factory if factory
        end
      end

      # @api private
      # @since 0.1.1
      def claim_start(pid)
        @mutex.synchronize do
          reset_fork_state(pid)
          return [@session_factory, nil] if @pid == pid

          initial_gen = @generation
          @start_cv.wait(@mutex) while @starting_pid == pid && @generation == initial_gen
          return [@session_factory, nil] if @pid == pid
          return [nil, nil] if @generation != initial_gen

          @starting_pid = pid
          [nil, @generation]
        end
      end

      # @api private
      # @since 0.1.1
      def start_components(pid, generation)
        # Objects inherited from a parent process are dropped, never stopped.
        sessions = Sessions.new
        hub = Hub.new(backend: @backend, sessions: sessions, logger: @logger, instrumenter: @instrumenter)
        backend_started = false
        hub_started = false
        executor = nil
        reactor = nil
        committed = false

        @backend.start
        backend_started = true
        return nil if stale_generation?(generation)

        executor = Executor.new(threads: @executor_threads, on_error: ->(error) { report(error) })
        reactor = build_reactor(sessions)
        session_factory = build_session_factory(sessions, hub, executor, reactor)
        hub.start
        hub_started = true

        committed = commit_start(pid, generation, sessions, hub, executor, reactor, session_factory)
        return nil unless committed

        safely { Logging.info(@logger, "server started", pid: pid) }
        session_factory
      ensure
        abort_start(pid, generation, hub, hub_started, executor, reactor, backend_started) unless committed
      end

      # @api private
      # @since 0.1.1
      def commit_start(pid, generation, sessions, hub, executor, reactor, session_factory)
        @mutex.synchronize do
          return false unless @generation == generation && @starting_pid == pid

          @sessions = sessions
          @hub = hub
          @executor = executor
          @reactor = reactor
          @session_factory = session_factory
          @pid = pid
          @starting_pid = nil
          @start_cv.broadcast
          true
        end
      end

      # @api private
      # @since 0.1.1
      def abort_start(pid, generation, hub, hub_started, executor, reactor, backend_started)
        safely { hub.stop } if hub_started
        safely { executor&.shutdown(SHUTDOWN_TIMEOUT) }
        safely { reactor&.stop }
        safely { @backend.stop } if backend_started
      ensure
        @mutex.synchronize do
          if @starting_pid == pid && @generation == generation
            @starting_pid = nil
            @start_cv.broadcast
          end
        end
      end

      # @api private
      # @since 0.1.1
      def reset_fork_state(pid)
        return if @cv_pid == pid

        @start_cv = ConditionVariable.new
        @cv_pid = pid
        @starting_pid = nil
        @sessions = nil
        @hub = nil
        @executor = nil
        @reactor = nil
        @session_factory = nil
        @pid = nil
      end

      # @api private
      # @since 0.1.1
      def stale_generation?(generation)
        @mutex.synchronize { @generation != generation }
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
      def safely
        yield
      rescue StandardError
        nil
      end

      # @api private
      # @since 0.1.1
      def detach_owned
        @mutex.synchronize do
          reset_fork_state(Process.pid)
          @generation += 1
          @starting_pid = nil
          owned = @pid == Process.pid ? [@sessions, @hub, @executor, @reactor] : nil
          @sessions = nil
          @hub = nil
          @executor = nil
          @reactor = nil
          @session_factory = nil
          @pid = nil
          @start_cv.broadcast
          owned
        end
      end

      # @api private
      # @since 0.1.1
      def stop_components(sessions, hub, executor, reactor)
        sessions.each { |session| session.close_requested(CloseCode::GOING_AWAY) }
      ensure
        begin
          safely { hub.stop }
        ensure
          begin
            executor.shutdown(SHUTDOWN_TIMEOUT)
          ensure
            reactor.stop
          end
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
