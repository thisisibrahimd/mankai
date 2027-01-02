# frozen_string_literal: true

require "mankai/jobs"

module Mankai
  module Workflows
    module Jobs
      # Library job (`mankai.workflows.activity_watchdog`) that enforces activity schedule-to-start,
      # start-to-close, and schedule-to-close timeouts without interrupting worker threads.
      #
      # @api private
      # @since 0.1.0
      class ActivityWatchdog < Mankai::Jobs::Job
        config.queue = DEFAULT_QUEUE
        config.transactional = true
        config.max_attempts = 10

        # @param executor [Engine::Executor]
        #
        # @api private
        # @since 0.1.0
        def initialize(executor:)
          super()
          @executor = executor
        end

        # @param workflow_id [String]
        # @param run_id [String]
        # @param seq [Integer]
        # @param attempt [Integer]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def call(workflow_id:, run_id:, seq:, attempt:)
          @executor.check_activity_timeout(
            workflow_id: workflow_id,
            run_id: run_id,
            seq: seq,
            attempt: attempt
          )
        end
      end
    end
  end
end
