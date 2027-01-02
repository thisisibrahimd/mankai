# frozen_string_literal: true

require "dry/configurable"
require "dry/monads"
require "dry/schema"

module Mankai
  module Workflows
    # Base class for durable workflow activities.
    #
    # Activities are thin container components that perform side-effecting work (delegating
    # business logic to `Dry::Operation` in Hanami apps). Subclasses declare optional settings
    # (`queue`, `retry_policy`, `timeouts`, `transactional`, `timeout`) and implement `#call(**)`.
    #
    # Long-running activities can report progress with {#heartbeat}, resume from previous
    # attempts with {#heartbeat_details}, inspect metadata via {#activity_info}, or hand out a
    # one-time completion token with {#async_completion!}.
    #
    # @api public
    # @since 0.1.0
    class Activity
      extend Dry::Configurable
      include Dry::Monads[:result]

      setting :queue, default: "default"
      setting :retry_policy
      setting :timeouts
      setting :transactional, default: false
      setting :timeout
      setting :input_schema

      # Class-level declarative DSL for activity definitions.
      #
      # @api public
      # @since 0.1.0
      module ClassMethods
        # Declares or returns the `dry-schema` JSON schema for validating activity input.
        #
        # @return [Dry::Schema::JSON, nil]
        #
        # @api public
        # @since 0.1.0
        def input_schema(&block)
          config.input_schema = Dry::Schema.JSON(&block) if block
          config.input_schema
        end

        # Configures or returns the activity's coerced {RetryPolicy}.
        #
        # @param options [Hash]
        # @return [RetryPolicy]
        #
        # @api public
        # @since 0.1.0
        def retry_policy(**options)
          config.retry_policy = RetryPolicy.new(**options) unless options.empty?
          RetryPolicy.coerce(config.retry_policy)
        end

        # Configures or returns the activity's coerced {Timeouts}.
        #
        # @param options [Hash]
        # @return [Timeouts]
        #
        # @api public
        # @since 0.1.0
        def timeouts(**options)
          config.timeouts = Timeouts.new(**options) unless options.empty?
          Timeouts.coerce(config.timeouts)
        end
      end

      extend ClassMethods

      # Executes the activity with keyword arguments from the workflow.
      #
      # @api public
      # @since 0.1.0
      def call(**)
        raise NotImplementedError, "#{self.class} must implement #call"
      end

      # Reports liveness and optional size-capped JSON progress details to the workflow store,
      # throttled monotonically. Raises {CancelledError} when the workflow or scope is cancelled.
      #
      # @param details [Object]
      # @return [nil]
      # @raise [Mankai::Workflows::CancelledError]
      #
      # @api public
      # @since 0.1.0
      def heartbeat(details = Store::UNSET)
        ActivityContext.current!.heartbeat(details)
      end

      # Returns the last heartbeat details reported by a previous (or current) attempt.
      #
      # @return [Object]
      #
      # @api public
      # @since 0.1.0
      def heartbeat_details
        ActivityContext.current!.heartbeat_details
      end

      # Returns immutable metadata about the running activity attempt.
      #
      # @return [ActivityContext::Info]
      #
      # @api public
      # @since 0.1.0
      def activity_info
        ActivityContext.current!.info
      end

      # Opts this activity attempt into external async completion and returns a one-time
      # 256-bit completion token for `Client#complete_activity` / `Client#fail_activity`.
      #
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def async_completion!
        ActivityContext.current!.async_completion!
      end
    end
  end
end
