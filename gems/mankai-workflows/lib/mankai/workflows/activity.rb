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
    end
  end
end
