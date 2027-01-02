# frozen_string_literal: true

module Mankai
  module Workflows
    module Engine
      # Non-blocking Fiber scheduler installed on the current thread while workflow code runs.
      #
      # Refuses blocking IO, `Kernel#sleep`, process waits, and DNS lookups with
      # {Mankai::Workflows::IllegalCallError}, while implementing {#block} and {#unblock} cleanly
      # so contended `Mutex` locks (such as Zeitwerk autoloading) work without hanging.
      #
      # @api private
      # @since 0.1.0
      class FiberScheduler
        # @param workflow_name [String]
        #
        # @api private
        # @since 0.1.0
        def initialize(workflow_name: "Workflow")
          @workflow_name = workflow_name
          @mutex = Mutex.new
          @cond = ConditionVariable.new
          @unblocked = {}.compare_by_identity
        end

        # Called by Ruby when a non-blocking Fiber attempts blocking IO.
        #
        # @raise [Mankai::Workflows::IllegalCallError]
        #
        # @api private
        # @since 0.1.0
        def io_wait(_io, _events, _timeout)
          raise IllegalCallError,
            "Blocking IO is not allowed in workflow #{@workflow_name}; move IO into an activity"
        end

        # Called by Ruby when a non-blocking Fiber calls `Kernel#sleep`.
        #
        # @raise [Mankai::Workflows::IllegalCallError]
        #
        # @api private
        # @since 0.1.0
        def kernel_sleep(_duration = nil)
          raise IllegalCallError,
            "Kernel#sleep is not allowed in workflow #{@workflow_name}; use the durable `sleep(seconds)` helper instead"
        end

        # Called by Ruby when a non-blocking Fiber waits on a child process.
        #
        # @raise [Mankai::Workflows::IllegalCallError]
        #
        # @api private
        # @since 0.1.0
        def process_wait(_pid, _flags)
          raise IllegalCallError,
            "Process.wait is not allowed in workflow #{@workflow_name}; move subprocesses into an activity"
        end

        # Called by Ruby when a non-blocking Fiber resolves a hostname.
        #
        # @raise [Mankai::Workflows::IllegalCallError]
        #
        # @api private
        # @since 0.1.0
        def address_resolve(_hostname)
          raise IllegalCallError,
            "Network/DNS resolution is not allowed in workflow #{@workflow_name}; move network calls into an activity"
        end

        # Suspends the current thread until {#unblock} is called for the current Fiber (or
        # `timeout` seconds elapse), allowing contended `Mutex` locks to succeed safely.
        #
        # @param _blocker [Object]
        # @param timeout [Numeric, nil]
        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def block(_blocker, timeout = nil)
          fiber = Fiber.current
          deadline = timeout ? Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f : nil

          Fiber.new(blocking: true) {
            @mutex.synchronize do
              until @unblocked.delete(fiber)
                break unless wait_until_deadline(deadline)
              end
            end
          }.resume
          true
        end

        # Wakes a Fiber blocked in {#block}.
        #
        # @param _blocker [Object]
        # @param fiber [Fiber]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def unblock(_blocker, fiber)
          @mutex.synchronize do
            @unblocked[fiber] = true
            @cond.broadcast
          end
        end

        # Optional Ruby 3.4+/4.0 scheduler hook invoked when a blocked Fiber is interrupted.
        #
        # @param fiber [Fiber]
        # @param _exception [Exception]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def fiber_interrupt(fiber, _exception)
          unblock(nil, fiber)
        end

        # Called by Ruby when the scheduler is cleared via `Fiber.set_scheduler(nil)`.
        #
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def close
          @mutex.synchronize { @cond.broadcast }
        end

        private

        # @api private
        # @since 0.1.0
        def wait_until_deadline(deadline)
          if deadline.nil?
            @cond.wait(@mutex)
            return true
          end

          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          return false if remaining <= 0

          @cond.wait(@mutex, remaining)
          true
        end
      end
    end
  end
end
