# frozen_string_literal: true

module Mankai
  module Workflows
    module Engine
      # Enqueues workflow engine jobs (`mankai.workflows.*`) onto `mankai-jobs`.
      #
      # @api private
      # @since 0.1.0
      class Dispatcher
        # @param enqueuer [#call] `mankai-jobs` enqueuer (`queue.enqueuer`)
        # @param default_queue [String] queue for workflow tasks, timers, watchdogs, and cleanup
        # @param task_priority [Integer] default priority for workflow tasks
        #
        # @api private
        # @since 0.1.0
        def initialize(enqueuer:, default_queue: DEFAULT_QUEUE, task_priority: DEFAULT_TASK_PRIORITY)
          @enqueuer = enqueuer
          @default_queue = default_queue
          @task_priority = task_priority
        end

        # Enqueues a workflow task job (`mankai.workflows.task`).
        #
        # @param workflow_id [String]
        # @param run_id [String]
        # @param queue [String, nil]
        # @param priority [Integer, nil]
        # @param at [Time, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def enqueue_workflow_task(workflow_id:, run_id:, queue: nil, priority: nil, at: nil)
          options = {queue: queue || @default_queue, priority: priority.nil? ? @task_priority : priority}
          options[:at] = at.getutc if at
          enqueue!("mankai.workflows.task", {workflow_id: workflow_id, run_id: run_id}, **options)
        end

        # Enqueues an activity execution job (`mankai.workflows.activity_task`).
        #
        # @param workflow_id [String]
        # @param run_id [String]
        # @param seq [Integer]
        # @param attempt [Integer]
        # @param input [Hash]
        # @param queue [String]
        # @param at [Time, nil]
        # @param wait [Numeric, nil]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def enqueue_activity_task(workflow_id:, run_id:, seq:, attempt:, input:, queue:, at: nil, wait: nil)
          options = {queue: queue}
          options[:at] = at.getutc if at
          options[:wait] = wait if wait
          enqueue!(
            "mankai.workflows.activity_task",
            {workflow_id: workflow_id, run_id: run_id, seq: seq, attempt: attempt, input: input},
            **options
          )
        end

        # Enqueues a durable timer firing job (`mankai.workflows.timer_fired`).
        #
        # @param workflow_id [String]
        # @param run_id [String]
        # @param seq [Integer]
        # @param at [Time]
        # @param execution_timeout [Boolean]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def enqueue_timer(workflow_id:, run_id:, seq:, at:, execution_timeout: false)
          enqueue!(
            "mankai.workflows.timer_fired",
            {workflow_id: workflow_id, run_id: run_id, seq: seq, execution_timeout: execution_timeout},
            queue: @default_queue,
            at: at.getutc
          )
        end

        # Enqueues an activity timeout watchdog job (`mankai.workflows.activity_watchdog`).
        #
        # @param workflow_id [String]
        # @param run_id [String]
        # @param seq [Integer]
        # @param attempt [Integer]
        # @param at [Time]
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def enqueue_activity_watchdog(workflow_id:, run_id:, seq:, attempt:, at:)
          enqueue!(
            "mankai.workflows.activity_watchdog",
            {workflow_id: workflow_id, run_id: run_id, seq: seq, attempt: attempt},
            queue: @default_queue,
            at: at.getutc
          )
        end

        private

        # @api private
        # @since 0.1.0
        def enqueue!(job_key, args, **options)
          result = @enqueuer.call(job_key, args, **options)
          return result if result.success?

          raise Error, "Failed to enqueue #{job_key}: #{result.failure.inspect}"
        end
      end
    end
  end
end
