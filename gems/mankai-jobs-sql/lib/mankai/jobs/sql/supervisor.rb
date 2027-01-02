# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Starts the configured processes and keeps them running.
      #
      # mode: :fork   each process is a forked child (default; isolates crashes and memory)
      #       :async  each process is a thread in this process (lighter; good for small apps)
      #
      # It also fails jobs left claimed by dead processes: at boot (orphans), when a child exits
      # unexpectedly, and periodically for processes whose heartbeats stopped.
      #
      # Signals (when run from the CLI):
      #   TERM, INT  graceful: stop processes, wait up to shutdown_timeout, then force them
      #   QUIT       immediate: children exit at once; their in-flight jobs go back to ready
      #
      # @api private
      # @since 0.1.0
      class Supervisor < Processes::Base
        # @api private
        # @since 0.1.0
        Spec = Data.define(:kind, :options)

        # @param fork_boot_timeout [Numeric] seconds a forked child has to register itself before
        #   it is killed and replaced (e.g. stuck loading the app)
        # @param databases [Array<Sequel::Database>, nil] every database to disconnect before a
        #   fork, so no child inherits an open connection (default: the store's database)
        #
        # @api private
        # @since 0.1.0
        def initialize(specs:, build:, mode: :fork, shutdown_timeout: 5, alive_threshold: 300, fork_boot_timeout: 300,
                       databases: nil, **)
          super(**)
          @databases = (databases || [store.db]).uniq(&:object_id)
          raise ConfigurationError, "mode must be :fork or :async" unless %i[fork async].include?(mode)
          raise ConfigurationError, "no processes to supervise" if specs.empty?

          @specs = specs
          @mode = mode
          @shutdown_timeout = shutdown_timeout
          @alive_threshold = alive_threshold
          @signals = []
          # Held by the timers while they use the database, and around each fork: a connection in
          # use by another thread at fork time leaves the child a copy of its lock, held forever,
          # so closing the inherited connection (as SQLite does after a fork) never returns.
          @fork_lock = Mutex.new
          @children = children_for(mode, build, fork_boot_timeout)
        end

        # @api private
        # @since 0.1.0
        def metadata
          {mode: @mode, processes: @specs.map(&:kind)}
        end

        # Runs until stopped, handling signals.
        #
        # @api private
        # @since 0.1.0
        def run_with_signals
          previous = %w[TERM INT QUIT].to_h { |signal|
            [signal, trap(signal) {
              @signals << signal
              @sleeper.wake_up
            }]
          }
          run
        ensure
          previous&.each { |signal, handler| trap(signal, handler || "DEFAULT") }
        end

        private

        # @api private
        # @since 0.1.0
        def boot
          super
          store.rescue_orphaned_claims
          store.processes.prune(alive_threshold: @alive_threshold, excluding: id)
          @maintenance = Runtime::Timer.new(@heartbeat_interval, on_error: method(:log_error)) {
            timer_work { store.processes.prune(alive_threshold: @alive_threshold, excluding: id) }
          }.start
        end

        # @api private
        # @since 0.1.0
        def work
          @specs.each { |spec| @children.start(spec, supervisor_id: id) }

          until stopped?
            @sleeper.sleep(1)
            handle_signals
            replace_dead_children unless stopped?
          end
        ensure
          stop_children
        end

        # @api private
        # @since 0.3.0
        def replace_dead_children
          @children.replace_dead(supervisor_id: id)
        rescue StandardError => exception
          log_error(exception)
        end

        # @api private
        # @since 0.3.0
        def stop_children
          return if @children.empty?

          @immediate ? terminate_immediately : terminate_gracefully
        rescue StandardError => exception
          log_error(exception)
        end

        # Stopping on purpose (TERM past the timeout, or QUIT) is not a crash: children that did not
        # deregister themselves are deregistered here, which puts their jobs back in ready.
        #
        # @api private
        # @since 0.1.0
        def shutdown
          @maintenance&.stop
          release_children if id
          super
        end

        # @api private
        # @since 0.1.0
        def handle_signals
          while (signal = @signals.shift)
            @immediate = true if signal == "QUIT"
            stop
          end
        end

        # @api private
        # @since 0.1.0
        def children_for(mode, build, boot_timeout)
          if mode == :fork
            ForkedChildren.new(
              build: build, store: store, databases: @databases, logger: logger, on_error: method(:log_error),
              boot_timeout: boot_timeout, fork_lock: @fork_lock
            )
          else
            ThreadedChildren.new(build: build, logger: logger, on_error: method(:log_error))
          end
        end

        # @api private
        # @since 0.1.0
        def timer_work(&)
          @fork_lock.synchronize(&)
        end

        # Children wait shutdown_timeout for running jobs, then deregister; allow time for that.
        #
        # @api private
        # @since 0.1.0
        def terminate_gracefully
          @children.stop(supervisor_id: id, timeout: @shutdown_timeout + 2)
        ensure
          terminate_immediately unless @children.empty?
        end

        # @api private
        # @since 0.1.0
        def terminate_immediately
          @children.terminate
        end

        # @api private
        # @since 0.1.0
        def release_children
          store.processes.ids_supervised_by(id).each { |process_id| store.processes.deregister(process_id) }
        rescue StandardError => exception
          log_error(exception)
        end
      end
    end
  end
end
