# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable snapshot describing a workflow run.
    #
    # @api public
    # @since 0.1.0
    RunDescription = Data.define(
      :workflow_id,
      :run_id,
      :type,
      :status,
      :close_reason,
      :queue,
      :input,
      :result,
      :error,
      :parent_run_id,
      :continued_from_run_id,
      :history_length,
      :execution_deadline,
      :started_at,
      :closed_at,
      :updated_at
    )

    # @api public
    # @since 0.1.0
    class RunDescription
      # @api public
      # @since 0.1.0
      def initialize(
        workflow_id:,
        run_id:,
        type:,
        status:,
        queue:,
        started_at:,
        updated_at:,
        close_reason: nil,
        input: nil,
        result: nil,
        error: nil,
        parent_run_id: nil,
        continued_from_run_id: nil,
        history_length: 0,
        execution_deadline: nil,
        closed_at: nil
      )
        super(
          workflow_id: workflow_id.dup.freeze,
          run_id: run_id.dup.freeze,
          type: type.dup.freeze,
          status: status.dup.freeze,
          close_reason: close_reason&.dup&.freeze,
          queue: queue.dup.freeze,
          input: Values.deep_freeze(input),
          result: Values.deep_freeze(result),
          error: error.is_a?(Hash) ? Problem.from_h(error) : error,
          parent_run_id: parent_run_id&.dup&.freeze,
          continued_from_run_id: continued_from_run_id&.dup&.freeze,
          history_length: history_length,
          execution_deadline: normalize_utc(execution_deadline),
          started_at: normalize_utc(started_at),
          closed_at: normalize_utc(closed_at),
          updated_at: normalize_utc(updated_at)
        )
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def closed?
        Status.closed?(status)
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def open?
        Status.open?(status)
      end

      private

      # @api private
      # @since 0.1.0
      def normalize_utc(time)
        return nil if time.nil?

        time.is_a?(Time) ? time.getutc : time
      end
    end
  end
end
