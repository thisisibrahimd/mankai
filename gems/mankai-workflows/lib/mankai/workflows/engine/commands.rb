# frozen_string_literal: true

module Mankai
  module Workflows
    module Engine
      # Immutable command values produced by workflow execution and applied by the executor.
      #
      # @api private
      # @since 0.1.0
      module Commands
        # @api private
        # @since 0.1.0
        ScheduleActivity = Data.define(:key, :input, :queue, :retry_policy, :timeouts, :shielded, :scope_id) do
          # @api private
          # @since 0.1.0
          def initialize(key:, input:, queue:, retry_policy:, timeouts:, shielded: false, scope_id: "0")
            super
          end
        end

        # @api private
        # @since 0.1.0
        CancelActivity = Data.define(:scheduled_seq)

        # @api private
        # @since 0.1.0
        ScheduleTimer = Data.define(:duration, :fire_at, :scope_id, :local_attempt) do
          # @api private
          # @since 0.1.0
          def initialize(duration:, fire_at:, scope_id: "0", local_attempt: nil)
            super
          end
        end

        # @api private
        # @since 0.1.0
        CancelTimer = Data.define(:scheduled_seq, :reason)

        # @api private
        # @since 0.1.0
        CancelScope = Data.define(:scope_id, :reason, :activity_seqs, :timer_seqs, :child_workflow_ids) do
          # @api private
          # @since 0.1.0
          def initialize(scope_id:, reason: nil, activity_seqs: [], timer_seqs: [], child_workflow_ids: [])
            super(
              scope_id: scope_id,
              reason: reason,
              activity_seqs: activity_seqs.dup.freeze,
              timer_seqs: timer_seqs.dup.freeze,
              child_workflow_ids: child_workflow_ids.dup.freeze
            )
          end
        end

        # @api private
        # @since 0.1.0
        ConsumeSignal = Data.define(:signal_id, :name, :signal_seq)

        # @api private
        # @since 0.1.0
        RecordSideEffect = Data.define(:value)

        # @api private
        # @since 0.1.0
        RecordMarker = Data.define(:patch)

        # @api private
        # @since 0.1.0
        RecordLocalActivity = Data.define(:key, :outcome)

        # @api private
        # @since 0.1.0
        RecordNotification = Data.define(:name, :payload)

        # @api private
        # @since 0.1.0
        UpsertSearchAttributes = Data.define(:attributes)

        # @api private
        # @since 0.1.0
        StartChildWorkflow = Data.define(
          :type,
          :workflow_id,
          :input,
          :queue,
          :parent_close_policy,
          :execution_timeout,
          :scope_id
        ) do
          # @api private
          # @since 0.1.0
          def initialize(
            type:,
            workflow_id:,
            input:,
            queue: nil,
            parent_close_policy: "terminate",
            execution_timeout: nil,
            scope_id: "0"
          )
            super
          end
        end

        # @api private
        # @since 0.1.0
        CompleteUpdate = Data.define(:update_id, :reply)

        # @api private
        # @since 0.1.0
        FailUpdate = Data.define(:update_id, :problem)

        # @api private
        # @since 0.1.0
        ContinueAsNew = Data.define(:input)

        # @api private
        # @since 0.1.0
        CompleteWorkflow = Data.define(:result)

        # @api private
        # @since 0.1.0
        FailWorkflow = Data.define(:problem, :close_reason)

        # @api private
        # @since 0.1.0
        CancelWorkflow = Data.define(:reason)
      end
    end
  end
end
