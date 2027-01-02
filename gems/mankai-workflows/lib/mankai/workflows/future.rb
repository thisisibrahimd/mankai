# frozen_string_literal: true

module Mankai
  module Workflows
    # Handle to an asynchronous workflow block started with `Workflow#async`.
    #
    # Futures execute deterministically as child Fibers managed by the workflow engine.
    #
    # @api public
    # @since 0.1.0
    class Future
      # @return [Integer] deterministic creation sequence within this workflow task
      #
      # @api private
      # @since 0.1.0
      attr_reader :id

      # @return [CancellationScope] scope owning this future's commands
      #
      # @api private
      # @since 0.1.0
      attr_reader :scope

      # @param context [Engine::Context]
      # @param id [Integer]
      # @param scope [CancellationScope]
      #
      # @api private
      # @since 0.1.0
      def initialize(context:, id:, scope:)
        @context = context
        @id = id
        @scope = scope
        @state = :pending
        @value = nil
        @error = nil
        @completion_order = nil
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def done?
        @state != :pending
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def resolved?
        @state == :resolved
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def rejected?
        @state == :rejected
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def cancelled?
        @state == :rejected && @error.is_a?(CancelledError)
      end

      # @return [Integer, nil] deterministic order in which this future finished
      #
      # @api private
      # @since 0.1.0
      attr_reader :completion_order

      # @return [Exception, nil]
      #
      # @api private
      # @since 0.1.0
      attr_reader :error

      # Waits for this future to finish and returns its value (or re-raises its error).
      #
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      def value
        @context.await_future(self)
        raise @error if @state == :rejected

        @value
      end

      # Alias of {#value}.
      #
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      alias_method :await, :value

      # Cancels this future's cancellation scope.
      #
      # @param reason [String, nil]
      # @return [void]
      #
      # @api public
      # @since 0.1.0
      def cancel(reason = nil)
        @scope.cancel(reason)
      end

      # Marks this future as resolved with `value`.
      #
      # @api private
      # @since 0.1.0
      def resolve!(value, order:)
        return if done?

        @state = :resolved
        @value = value
        @completion_order = order
      end

      # Marks this future as rejected with `error`.
      #
      # @api private
      # @since 0.1.0
      def reject!(error, order:)
        return if done?

        @state = :rejected
        @error = error
        @completion_order = order
      end

      # Returns the already-resolved value without awaiting (caller must ensure {#done?}).
      #
      # @api private
      # @since 0.1.0
      def raw_value
        @value
      end
    end
  end
end
