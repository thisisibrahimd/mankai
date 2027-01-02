# frozen_string_literal: true

module Mankai
  module Workflows
    module Engine
      # Event type names recorded in a workflow run's append-only history.
      #
      # @api private
      # @since 0.1.0
      module Events
        # @api private
        # @since 0.1.0
        WORKFLOW_STARTED = "WorkflowStarted"

        # @api private
        # @since 0.1.0
        WORKFLOW_COMPLETED = "WorkflowCompleted"

        # @api private
        # @since 0.1.0
        WORKFLOW_CONTINUED_AS_NEW = "WorkflowContinuedAsNew"

        # @api private
        # @since 0.1.0
        WORKFLOW_FAULTED = "WorkflowFaulted"

        # @api private
        # @since 0.1.0
        WORKFLOW_CANCEL_REQUESTED = "WorkflowCancelRequested"

        # @api private
        # @since 0.1.0
        WORKFLOW_CANCELLED = "WorkflowCancelled"

        # @api private
        # @since 0.1.0
        WORKFLOW_TERMINATED = "WorkflowTerminated"

        # @api private
        # @since 0.1.0
        ACTIVITY_SCHEDULED = "ActivityScheduled"

        # @api private
        # @since 0.1.0
        ACTIVITY_COMPLETED = "ActivityCompleted"

        # @api private
        # @since 0.1.0
        ACTIVITY_FAILED = "ActivityFailed"

        # @api private
        # @since 0.1.0
        ACTIVITY_CANCELLED = "ActivityCancelled"

        # @api private
        # @since 0.1.0
        TIMER_SCHEDULED = "TimerScheduled"

        # @api private
        # @since 0.1.0
        TIMER_FIRED = "TimerFired"

        # @api private
        # @since 0.1.0
        TIMER_CANCELLED = "TimerCancelled"

        # @api private
        # @since 0.1.0
        SCOPE_CANCELLED = "ScopeCancelled"

        # @api private
        # @since 0.1.0
        SIGNAL_RECEIVED = "SignalReceived"

        # @api private
        # @since 0.1.0
        SIGNAL_CONSUMED = "SignalConsumed"

        # @api private
        # @since 0.1.0
        SIDE_EFFECT_RECORDED = "SideEffectRecorded"

        # @api private
        # @since 0.1.0
        MARKER_RECORDED = "MarkerRecorded"

        # @api private
        # @since 0.1.0
        LOCAL_ACTIVITY_RECORDED = "LocalActivityRecorded"

        # @api private
        # @since 0.1.0
        NOTIFICATION_RECORDED = "NotificationRecorded"

        # @api private
        # @since 0.1.0
        SEARCH_ATTRIBUTES_UPSERTED = "SearchAttributesUpserted"

        # @api private
        # @since 0.1.0
        CHILD_WORKFLOW_STARTED = "ChildWorkflowStarted"

        # @api private
        # @since 0.1.0
        CHILD_WORKFLOW_COMPLETED = "ChildWorkflowCompleted"

        # @api private
        # @since 0.1.0
        CHILD_WORKFLOW_FAULTED = "ChildWorkflowFaulted"

        # @api private
        # @since 0.1.0
        CHILD_WORKFLOW_CANCELLED = "ChildWorkflowCancelled"

        # @api private
        # @since 0.1.0
        UPDATE_ACCEPTED = "UpdateAccepted"

        # @api private
        # @since 0.1.0
        UPDATE_COMPLETED = "UpdateCompleted"

        # @api private
        # @since 0.1.0
        UPDATE_FAULTED = "UpdateFaulted"

        # @api private
        # @since 0.1.0
        ALL = [
          WORKFLOW_STARTED,
          WORKFLOW_COMPLETED,
          WORKFLOW_CONTINUED_AS_NEW,
          WORKFLOW_FAULTED,
          WORKFLOW_CANCEL_REQUESTED,
          WORKFLOW_CANCELLED,
          WORKFLOW_TERMINATED,
          ACTIVITY_SCHEDULED,
          ACTIVITY_COMPLETED,
          ACTIVITY_FAILED,
          ACTIVITY_CANCELLED,
          TIMER_SCHEDULED,
          TIMER_FIRED,
          TIMER_CANCELLED,
          SCOPE_CANCELLED,
          SIGNAL_RECEIVED,
          SIGNAL_CONSUMED,
          SIDE_EFFECT_RECORDED,
          MARKER_RECORDED,
          LOCAL_ACTIVITY_RECORDED,
          NOTIFICATION_RECORDED,
          SEARCH_ATTRIBUTES_UPSERTED,
          CHILD_WORKFLOW_STARTED,
          CHILD_WORKFLOW_COMPLETED,
          CHILD_WORKFLOW_FAULTED,
          CHILD_WORKFLOW_CANCELLED,
          UPDATE_ACCEPTED,
          UPDATE_COMPLETED,
          UPDATE_FAULTED
        ].freeze

        # Event types that correspond directly to commands issued by workflow code in order.
        #
        # @api private
        # @since 0.1.0
        COMMAND_EVENTS = [
          ACTIVITY_SCHEDULED,
          TIMER_SCHEDULED,
          SCOPE_CANCELLED,
          SIGNAL_CONSUMED,
          SIDE_EFFECT_RECORDED,
          MARKER_RECORDED,
          LOCAL_ACTIVITY_RECORDED,
          NOTIFICATION_RECORDED,
          SEARCH_ATTRIBUTES_UPSERTED,
          CHILD_WORKFLOW_STARTED
        ].freeze
      end
    end
  end
end
