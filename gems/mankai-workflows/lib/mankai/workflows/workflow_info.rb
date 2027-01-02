# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable metadata about the currently executing workflow run, returned by `Workflow#info`.
    #
    # @api public
    # @since 0.1.0
    WorkflowInfo = Data.define(
      :workflow_id,
      :run_id,
      :type,
      :queue,
      :started_at,
      :history_length,
      :continue_as_new_suggested,
      :memo,
      :search_attributes,
      :parent_run_id,
      :continued_from_run_id,
      :continuation_count,
      :child_depth,
      :metadata
    )

    # @api public
    # @since 0.1.0
    class WorkflowInfo
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def continue_as_new_suggested?
        continue_as_new_suggested == true
      end
    end
  end
end
