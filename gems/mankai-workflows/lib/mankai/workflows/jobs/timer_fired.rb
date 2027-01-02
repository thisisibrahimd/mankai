# frozen_string_literal: true

require "mankai/jobs"

module Mankai
  module Workflows
    module Jobs
      # Library job (`mankai.workflows.timer_fired`) that fires a durable workflow timer or
      # enforces a workflow's `execution_timeout` deadline.
      #
      # @api private
      # @since 0.1.0
      class TimerFired < Mankai::Jobs::Job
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
        # @param execution_timeout [Boolean]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def call(workflow_id:, run_id:, seq:, execution_timeout: false)
          @executor.fire_timer(
            workflow_id: workflow_id,
            run_id: run_id,
            seq: seq,
            execution_timeout: execution_timeout
          )
        end
      end
    end
  end
end
