# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable context value passed through client, workflow task, and activity attempt
    # interceptors (`call(context) { |ctx| ... }`).
    #
    # Interceptors receive an immutable `InterceptorContext` and may derive a new context via
    # `#with(...)` (for example to attach JSON-safe metadata such as `request_id`) before yielding.
    #
    # @api public
    # @since 0.1.0
    InterceptorContext = Data.define(
      :phase,
      :operation,
      :workflow_id,
      :run_id,
      :workflow_type,
      :activity_key,
      :attempt,
      :metadata
    )

    # @api public
    # @since 0.1.0
    class InterceptorContext
      # @api public
      # @since 0.1.0
      def initialize(
        phase:,
        operation:,
        workflow_id: nil,
        run_id: nil,
        workflow_type: nil,
        activity_key: nil,
        attempt: nil,
        metadata: {}
      )
        super(
          phase: phase,
          operation: operation,
          workflow_id: freeze_optional(workflow_id),
          run_id: freeze_optional(run_id),
          workflow_type: freeze_optional(workflow_type),
          activity_key: freeze_optional(activity_key),
          attempt: attempt,
          metadata: Values.deep_freeze(metadata || {})
        )
      end

      # Executes an ordered interceptor chain around `terminal_block`.
      #
      # @param interceptors [Array<#call>]
      # @param context [InterceptorContext]
      # @yieldparam ctx [InterceptorContext]
      # @return [Object]
      #
      # @api private
      # @since 0.1.0
      def self.run_chain(interceptors, context, &terminal_block)
        return yield(context) if interceptors.nil? || interceptors.empty?

        invoke_at(interceptors, 0, context, terminal_block)
      end

      # Validates that `list` is an Array of callable interceptors.
      #
      # @param list [Object]
      # @param name [Symbol]
      # @return [Array<#call>]
      # @raise [Mankai::Workflows::ConfigurationError]
      #
      # @api private
      # @since 0.1.0
      def self.validate_chain!(list, name:)
        unless list.is_a?(Array) && list.all? { |item| item.respond_to?(:call) }
          raise ConfigurationError,
            "config.#{name} must be an Array of callables responding to #call, got #{list.inspect}"
        end

        list.dup.freeze
      end

      # @api private
      # @since 0.1.0
      def self.invoke_at(interceptors, index, current_context, terminal_block)
        return terminal_block.call(current_context) if index >= interceptors.length

        interceptor = interceptors[index]
        interceptor.call(current_context) do |next_context = current_context|
          invoke_at(interceptors, index + 1, next_context || current_context, terminal_block)
        end
      end
      private_class_method :invoke_at

      private

      # @api private
      # @since 0.1.0
      def freeze_optional(value)
        value&.dup&.freeze
      end
    end
  end
end
