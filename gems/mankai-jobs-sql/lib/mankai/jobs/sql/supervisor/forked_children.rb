# frozen_string_literal: true

require "socket"

module Mankai
  module Jobs
    module SQL
      class Supervisor
        # Runs each supervised process as a forked child (mode: :fork). Isolates crashes and memory;
        # a child that exits without deregistering has its claimed jobs failed.
        #
        # @api private
        # @since 0.1.0
        class ForkedChildren
          # Seconds to wait after SIGQUIT before escalating to SIGKILL in #terminate.
          #
          # @api private
          # @since 0.3.0
          TERMINATE_TIMEOUT = 5

          # @param build [#call] builds a process from a Spec, in the child
          # @param boot_timeout [Numeric] seconds a child has to register itself before it is killed
          #   and replaced (e.g. stuck loading the app)
          # @param on_error [#call] logs an exception
          # @param databases [Array<Sequel::Database>] disconnected before every fork (default: the
          #   store's database)
          # @param fork_lock [Mutex] held around each fork, and by the supervisor's threads while
          #   they use the database
          # @param terminate_timeout [Numeric] seconds to wait for SIGQUIT before SIGKILL
          #
          # @api private
          # @since 0.1.0
          def initialize(build:, store:, logger:, on_error:, boot_timeout:, databases: [store.db],
                         fork_lock: Mutex.new, terminate_timeout: TERMINATE_TIMEOUT)
            @build = build
            @store = store
            @databases = databases
            @fork_lock = fork_lock
            @logger = logger
            @on_error = on_error
            @boot_timeout = boot_timeout
            @terminate_timeout = terminate_timeout
            @children = {} # pid => spec
            @booting = {} # pid => monotonic start time, until the child registers
          end

          # @api private
          # @since 0.1.0
          def empty?
            @children.empty?
          end

          # @api private
          # @since 0.1.0
          def start(spec, supervisor_id:)
            # Children must open their own connections; never share sockets across fork. That covers
            # the app's database too, not only the polling pool: jobs in the child use the app's.
            # Disconnect only closes idle connections, so the lock keeps the supervisor's timers
            # from holding one while it forks.
            pid = @fork_lock.synchronize do
              @databases.each(&:disconnect)
              fork { run_child(spec, supervisor_id) }
            end
            @children[pid] = spec
            @booting[pid] = monotonic
          end

          # Kills children stuck booting, and starts a new child for each one that exited.
          #
          # @api private
          # @since 0.1.0
          def replace_dead(supervisor_id:)
            kill_stuck_booting(supervisor_id)
            reap(supervisor_id, warn: true).each { |spec| start(spec, supervisor_id: supervisor_id) }
          end

          # Asks children to stop (they finish running jobs, then deregister), waiting up to
          # `timeout` seconds.
          #
          # @api private
          # @since 0.1.0
          def stop(supervisor_id:, timeout:)
            signal("TERM")
            deadline = monotonic + timeout
            until empty? || monotonic > deadline
              reap(supervisor_id, warn: false)
              sleep 0.1
            end
          end

          # Children exit at once; their in-flight jobs are released by the supervisor. Escalates
          # to SIGKILL if a child does not exit within `@terminate_timeout` seconds.
          #
          # @api private
          # @since 0.1.0
          def terminate
            signal("QUIT")
            wait_for_exit(@terminate_timeout)
            unless @children.empty?
              signal("KILL")
              reap_blocking
            end
            @children.clear
            @booting.clear
          end

          private

          # @api private
          # @since 0.1.0
          def run_child(spec, supervisor_id)
            # Clear inherited supervisor traps immediately so a signal during boot never hangs
            # the child waiting on the parent's sleeper.
            trap("TERM") { exit!(0) }
            trap("INT") { exit!(0) }
            trap("QUIT") { exit!(0) }
            process = @build.call(spec, supervisor_id: supervisor_id)
            process.watch_supervisor(::Process.ppid)
            trap("TERM") { process.stop }
            trap("INT") { process.stop }
            trap("QUIT") { exit!(0) }
            ::Process.setproctitle("mankai-jobs #{process.kind} (supervisor #{::Process.ppid})")
            process.run
            flush_and_exit!(0)
          rescue Exception => exception # rubocop:disable Lint/RescueException
            @on_error.call(exception)
            flush_and_exit!(1)
          end

          # @api private
          # @since 0.3.0
          def wait_for_exit(timeout)
            deadline = monotonic + timeout
            loop do
              reap_known_pids
              break if @children.empty? || monotonic >= deadline

              sleep [0.05, deadline - monotonic].min.clamp(0.005, 0.05)
            end
          end

          # @api private
          # @since 0.3.0
          def reap_known_pids
            @children.keys.each do |pid|
              waited_pid, = wait_child_nonblock(pid)
              next unless waited_pid

              @children.delete(pid)
              @booting.delete(pid)
            end
          end

          # @api private
          # @since 0.3.0
          def reap_blocking
            @children.keys.each do |pid|
              begin
                ::Process.waitpid(pid)
              rescue Errno::ECHILD
                nil
              end
              @children.delete(pid)
              @booting.delete(pid)
            end
          end

          # @api private
          # @since 0.1.0
          def kill_stuck_booting(supervisor_id)
            @booting.keys.each do |pid|
              started = @booting[pid]
              next unless started

              if @store.processes.find(pid: pid, supervisor_id: supervisor_id)
                @booting.delete(pid)
              elsif monotonic - started > @boot_timeout
                Jobs::Logging.warn(
                  @logger, "process boot timeout; replacing",
                  pid: pid, boot_timeout: @boot_timeout
                )
                @booting.delete(pid)
                ::Process.kill("KILL", pid)
              end
            rescue Errno::ESRCH
              @booting.delete(pid)
            rescue StandardError => exception
              @on_error.call(exception)
            end
          end

          # @return [Array<Spec>] specs of children that exited
          #
          # @api private
          # @since 0.1.0
          def reap(supervisor_id, warn:)
            exited = []
            @children.keys.each do |pid|
              waited_pid, status = wait_child_nonblock(pid)
              next unless waited_pid

              spec = @children.delete(pid)
              @booting.delete(pid)
              fail_jobs_of(pid, status, supervisor_id)
              log_child_exit(spec, pid, status) if warn
              exited << spec
            end
            exited
          end

          # @api private
          # @since 0.3.0
          def wait_child_nonblock(pid)
            ::Process.waitpid2(pid, ::Process::WNOHANG)
          rescue Errno::ECHILD
            [pid, nil]
          end

          # @api private
          # @since 0.3.0
          def log_child_exit(spec, pid, status)
            Jobs::Logging.warn(
              @logger, "process exited",
              kind: spec.kind, pid: pid, status: status.inspect
            )
          end

          # A child that exited without deregistering (crash, KILL, out of memory) leaves its row
          # and claims behind: fail those jobs so they can be inspected.
          #
          # @api private
          # @since 0.1.0
          def fail_jobs_of(pid, status, supervisor_id)
            row = @store.processes.find(pid: pid, hostname: Socket.gethostname, supervisor_id: supervisor_id)
            return unless row

            @store.processes.remove_exited(
              row[:id], ProcessExitError.new("process #{pid} exited unexpectedly: #{status.inspect}")
            )
          rescue StandardError => exception
            @on_error.call(exception)
          end

          # @api private
          # @since 0.1.0
          def signal(name)
            @children.each_key do |pid|
              ::Process.kill(name, pid)
            rescue Errno::ESRCH
              nil
            end
          end

          # exit! skips at_exit hooks (which belong to the parent) but also IO buffering, so flush.
          #
          # @api private
          # @since 0.1.0
          def flush_and_exit!(code)
            [$stdout, $stderr].each { |stream| stream.flush rescue nil } # rubocop:disable Style/RescueModifier
            exit!(code)
          end

          # @api private
          # @since 0.1.0
          def monotonic
            ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          end
        end
      end
    end
  end
end
