# frozen_string_literal: true

module Mankai
  module Workflows
    # Scoped cancellation handle yielded by `Workflow#cancellation_scope`.
    #
    # Scopes form a deterministic tree (`"0"`, `"0.1"`, `"0.1.2"`, ...). Cancelling a scope
    # cancels all pending activities, timers, child workflows, and futures started within that
    # scope and its descendants, without affecting work outside it.
    #
    # @api public
    # @since 0.1.0
    class CancellationScope
      # @return [String] deterministic integer path identifying this scope
      #
      # @api public
      # @since 0.1.0
      attr_reader :id

      # @return [CancellationScope, nil]
      #
      # @api private
      # @since 0.1.0
      attr_reader :parent

      # @return [String, nil]
      #
      # @api public
      # @since 0.1.0
      attr_reader :reason

      # @param context [Engine::Context]
      # @param id [String]
      # @param parent [CancellationScope, nil]
      #
      # @api private
      # @since 0.1.0
      def initialize(context:, id:, parent: nil)
        @context = context
        @id = id.dup.freeze
        @parent = parent
        @cancelled = false
        @reason = nil
        @next_child_index = 0
        @children = []
      end

      # @return [Boolean] true if this scope or any ancestor scope has been cancelled
      #
      # @api public
      # @since 0.1.0
      def cancelled?
        @cancelled || (@parent ? @parent.cancelled? : false)
      end

      # @return [String, nil] effective cancellation reason from this scope or nearest cancelled ancestor
      #
      # @api public
      # @since 0.1.0
      def cancel_reason
        return @reason if @cancelled

        @parent&.cancel_reason
      end

      # Cancels this scope and all descendant scopes, recording `ScopeCancelled` and cancelling
      # pending work owned by this subtree.
      #
      # @param reason [String, nil]
      # @return [nil]
      #
      # @api public
      # @since 0.1.0
      def cancel(reason = nil)
        return nil if @cancelled

        @context.cancel_scope(self, reason: reason)
        nil
      end

      # Checks whether `other_scope_id` is equal to or a descendant of this scope.
      #
      # @param other_scope_id [String]
      # @return [Boolean]
      #
      # @api private
      # @since 0.1.0
      def covers?(other_scope_id)
        other_scope_id == @id || other_scope_id.start_with?("#{@id}.")
      end

      # Creates a deterministic child scope under this scope.
      #
      # @return [CancellationScope]
      #
      # @api private
      # @since 0.1.0
      def spawn_child
        @next_child_index += 1
        child = self.class.new(context: @context, id: "#{@id}.#{@next_child_index}", parent: self)
        @children << child
        child
      end

      # Marks this scope and its subtree cancelled locally (called by {Engine::Context}).
      #
      # @api private
      # @since 0.1.0
      def mark_cancelled!(reason = nil)
        return if @cancelled

        @cancelled = true
        @reason = reason&.to_s&.dup&.freeze
        @children.each { |child| child.mark_cancelled!(reason) }
      end
    end
  end
end
