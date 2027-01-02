# frozen_string_literal: true

require "mankai/jobs"

module Mankai
  module Workflows
    module Jobs
      # Library job (`mankai.workflows.task`) that advances a workflow run by replaying its
      # history and atomically committing new events, activity/timer rows, enqueued jobs, and
      # run status.
      #
      # Runs with `transactional: true` and concurrency `{limit: 1, key: :workflow_id,
      # on_conflict: :block}`, and is never unique so concurrent signals are never dropped.
      #
      # @api private
      # @since 0.1.0
      class WorkflowTask < Mankai::Jobs::Job
        config.queue = DEFAULT_QUEUE
        config.priority = DEFAULT_TASK_PRIORITY
        config.transactional = true
        config.concurrency = {limit: 1, key: :workflow_id, on_conflict: :block}
        config.max_attempts = 25
        config.unique = nil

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
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def call(workflow_id:, run_id:)
          @executor.run_workflow_task(workflow_id: workflow_id, run_id: run_id)
        end
      end
    end
  end
end
