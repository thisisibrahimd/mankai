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
      :updated_at,
      :memo,
      :search_attributes,
      :continuation_count,
      :child_depth,
      :parent_workflow_id,
      :parent_seq,
      :parent_close_policy
    )

    # @api public
    # @since 0.1.0
    class RunDescription
      # @api public
      # @since 0.1.0
      def initialize(**attrs)
        normalized = normalize_attributes(attrs)
        super(**normalized)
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
      def normalize_attributes(attrs)
        defaults = {
          close_reason: nil, input: nil, result: nil, error: nil,
          parent_run_id: nil, continued_from_run_id: nil, history_length: 0,
          execution_deadline: nil, closed_at: nil, memo: nil, search_attributes: {},
          continuation_count: 0, child_depth: 0, parent_workflow_id: nil,
          parent_seq: nil, parent_close_policy: nil
        }
        merged = defaults.merge(attrs)
        normalize_strings!(merged)
        normalize_values_and_times!(merged)
        merged
      end

      # @api private
      # @since 0.1.0
      def normalize_strings!(merged)
        %i[
          workflow_id run_id type status close_reason queue
          parent_run_id continued_from_run_id parent_workflow_id parent_close_policy
        ].each do |key|
          val = merged[key]
          merged[key] = val.dup.freeze unless val.nil?
        end
      end

      # @api private
      # @since 0.1.0
      def normalize_values_and_times!(merged)
        merged[:input] = Values.deep_freeze(merged[:input])
        merged[:result] = Values.deep_freeze(merged[:result])
        merged[:memo] = Values.deep_freeze(merged[:memo])
        merged[:search_attributes] = Values.deep_freeze(merged[:search_attributes] || {})
        err = merged[:error]
        merged[:error] = err.is_a?(Hash) ? Problem.from_h(err) : err
        %i[execution_deadline started_at closed_at updated_at].each do |key|
          merged[key] = normalize_utc(merged[key])
        end
      end

      # @api private
      # @since 0.1.0
      def normalize_utc(time)
        return nil if time.nil?

        time.is_a?(Time) ? time.getutc : time
      end
    end
  end
end
