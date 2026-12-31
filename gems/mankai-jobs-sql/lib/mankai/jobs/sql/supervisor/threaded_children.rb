# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      class Supervisor
        # Runs each supervised process as a thread in this process (mode: :async). Lighter than
        # forking; good for small apps.
        #
        # @api private
        # @since 0.1.0
        class ThreadedChildren
          # @param build [#call] builds a process from a Spec
          # @param on_error [#call] logs an exception
          #
          # @api private
          # @since 0.1.0
          def initialize(build:, logger:, on_error:)
            @build = build
            @logger = logger
            @on_error = on_error
            @children = {} # thread => [spec, process]
          end

          # @api private
          # @since 0.1.0
          def empty?
            @children.empty?
          end

          # @api private
          # @since 0.1.0
          def start(spec, supervisor_id:)
            process = @build.call(spec, supervisor_id: supervisor_id)
            thread = Thread.new do
              Thread.current.name = "mankai-jobs-#{process.kind}"
              process.run
            rescue Exception => exception # rubocop:disable Lint/RescueException
              @on_error.call(exception)
            end
            @children[thread] = [spec, process]
          end

          # Starts a new thread for each one that exited.
          #
          # @api private
          # @since 0.1.0
          def replace_dead(supervisor_id:)
            @children.each_key.reject(&:alive?).each do |thread|
              spec, = @children.delete(thread)
              Jobs::Logging.warn(@logger, "thread exited; restarting", kind: spec.kind)
              start(spec, supervisor_id: supervisor_id)
            end
          end

          # Asks processes to stop (they finish running jobs, then deregister), waiting up to
          # `timeout` seconds.
          #
          # @api private
          # @since 0.1.0
          def stop(timeout:, **)
            @children.each_value { |(_, process)| process.stop }
            deadline = monotonic + timeout
            @children.delete_if { |thread, _| thread.join(0.1) } until empty? || monotonic > deadline
          end

          # Thread#kill runs ensure blocks, so each process still deregisters and releases its jobs.
          #
          # @api private
          # @since 0.1.0
          def terminate
            @children.each_key { |thread| thread.kill.join(1) }
            @children.clear
          end

          private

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
