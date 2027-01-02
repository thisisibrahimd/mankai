# frozen_string_literal: true

require "mankai/jobs"

module Mankai
  module Workflows
    module Jobs
      # Library job (`mankai.workflows.activity_task`) that executes one fenced activity attempt,
      # applies {RetryPolicy} on error, and records the outcome in the workflow's history.
      #
      # @api private
      # @since 0.1.0
      class ActivityTask < Mankai::Jobs::Job
        config.queue = "default"
        config.transactional = false
        config.max_attempts = 5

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
        # @param input [Hash]
        # @param time_limit [Mankai::Jobs::TimeLimit, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def call(workflow_id:, run_id:, seq:, attempt:, input: {}, time_limit: nil)
          @executor.execute_activity_attempt(
            workflow_id: workflow_id,
            run_id: run_id,
            seq: seq,
            attempt: attempt,
            input: input,
            time_limit: time_limit
          )
        end
      end
    end
  end
end
