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
        ScheduleActivity = Data.define(:key, :input, :queue, :retry_policy, :timeouts, :shielded)

        # @api private
        # @since 0.1.0
        CancelActivity = Data.define(:scheduled_seq)

        # @api private
        # @since 0.1.0
        ScheduleTimer = Data.define(:duration, :fire_at)

        # @api private
        # @since 0.1.0
        CancelTimer = Data.define(:scheduled_seq, :reason)

        # @api private
        # @since 0.1.0
        ConsumeSignal = Data.define(:signal_id, :name, :signal_seq)

        # @api private
        # @since 0.1.0
        RecordSideEffect = Data.define(:value)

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
