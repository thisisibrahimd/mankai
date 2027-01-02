# frozen_string_literal: true

module Mankai
  module Workflows
    # Handle to a child workflow started via `Workflow#start_child`.
    #
    # @api public
    # @since 0.1.0
    class ChildHandle
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      attr_reader :workflow_id

      # @return [String]
      #
      # @api public
      # @since 0.1.0
      attr_reader :type

      # @return [Integer] sequence number of `ChildWorkflowStarted` in the parent's history
      #
      # @api private
      # @since 0.1.0
      attr_reader :started_seq

      # @param context [Engine::Context]
      # @param workflow_id [String]
      # @param type [String]
      # @param started_seq [Integer]
      #
      # @api private
      # @since 0.1.0
      def initialize(context:, workflow_id:, type:, started_seq:)
        @context = context
        @workflow_id = workflow_id.dup.freeze
        @type = type.dup.freeze
        @started_seq = started_seq
      end

      # Waits durably for the child workflow to close and returns `Success(result)`,
      # `Failure[:child_faulted, problem]`, or `Failure[:child_cancelled, reason]`.
      #
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def result
        @context.await_child(@started_seq, workflow_id: @workflow_id)
      end

      # Alias of {#result}.
      #
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      alias_method :await, :result
    end
  end
end
