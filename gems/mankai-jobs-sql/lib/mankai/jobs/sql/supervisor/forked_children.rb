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
          # @param build [#call] builds a process from a Spec, in the child
          # @param boot_timeout [Numeric] seconds a child has to register itself before it is killed
          #   and replaced (e.g. stuck loading the app)
          # @param on_error [#call] logs an exception
          # @param databases [Array<Sequel::Database>] disconnected before every fork (default: the
          #   store's database)
          # @param fork_lock [Mutex] held around each fork, and by the supervisor's threads while
          #   they use the database
          #
          # @api private
          # @since 0.1.0
          def initialize(build:, store:, logger:, on_error:, boot_timeout:, databases: [store.db],
                         fork_lock: Mutex.new)
            @build = build
            @store = store
            @databases = databases
            @fork_lock = fork_lock
            @logger = logger
            @on_error = on_error
            @boot_timeout = boot_timeout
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

          # Children exit at once; their in-flight jobs are released by the supervisor.
          #
          # @api private
          # @since 0.1.0
          def terminate
            signal("QUIT")
            @children.each_key do |pid|
              ::Process.wait(pid)
            rescue Errno::ECHILD
              nil
            end
            @children.clear
          end

          private

          # @api private
          # @since 0.1.0
          def run_child(spec, supervisor_id)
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
          # @since 0.1.0
          def kill_stuck_booting(supervisor_id)
            @booting.each do |pid, started|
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
            end
          end

          # @return [Array<Spec>] specs of children that exited
          #
          # @api private
          # @since 0.1.0
          def reap(supervisor_id, warn:)
            exited = []
            loop do
              pid, status = ::Process.waitpid2(-1, ::Process::WNOHANG)
              break unless pid

              spec = @children.delete(pid) or next
              fail_jobs_of(pid, status, supervisor_id)
              if warn
                Jobs::Logging.warn(
                  @logger, "process exited",
                  kind: spec.kind, pid: pid, status: status.inspect
                )
              end
              exited << spec
            end
            exited
          rescue Errno::ECHILD
            exited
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
