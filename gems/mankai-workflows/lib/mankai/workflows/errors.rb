# frozen_string_literal: true

module Mankai
  module Workflows
    # Base exception for all errors raised by mankai-workflows.
    #
    # @api public
    # @since 0.1.0
    class Error < StandardError; end

    # Raised when workflow configuration, definitions, or provider setup is invalid.
    #
    # @api public
    # @since 0.1.0
    class ConfigurationError < Error; end

    # Raised when workflow code performs a forbidden non-deterministic operation during execution.
    #
    # @api public
    # @since 0.1.0
    class IllegalCallError < Error; end

    # Raised when replaying a workflow produces a command sequence that disagrees with recorded history.
    #
    # @api public
    # @since 0.1.0
    class NonDeterminismError < Error; end

    # Raised inside a workflow when an activity fails or times out and the caller unwraps or does
    # not handle the failure.
    #
    # @api public
    # @since 0.1.0
    class ActivityFailedError < Error
      # @api public
      # @since 0.1.0
      attr_reader :problem

      # @api public
      # @since 0.1.0
      def initialize(message = nil, problem: nil)
        @problem = problem
        super(message || problem&.detail || problem&.title || "Activity failed")
      end
    end

    # Raised when an unsupported runtime feature or backend capability is requested.
    #
    # @api public
    # @since 0.1.0
    class UnsupportedError < Error; end

    # Raised inside a workflow when cancellation is delivered outside a `shielded` block.
    #
    # @api public
    # @since 0.1.0
    class CancelledError < Error
      # @api public
      # @since 0.1.0
      attr_reader :reason

      # @api public
      # @since 0.1.0
      def initialize(reason = nil)
        @reason = reason
        super(reason ? "Workflow cancelled: #{reason}" : "Workflow cancelled")
      end
    end

    # Raised inside a workflow when a `with_timeout` block exceeds its deadline.
    #
    # @api public
    # @since 0.1.0
    class TimeoutError < Error
      # @return [Mankai::Workflows::Problem]
      #
      # @api public
      # @since 0.1.0
      attr_reader :problem

      # @param message [String, nil]
      # @param problem [Mankai::Workflows::Problem, nil]
      #
      # @api public
      # @since 0.1.0
      def initialize(message = nil, problem: nil)
        @problem = problem || Problem.timeout(detail: message || "Workflow block timed out")
        super(message || @problem.detail || @problem.title)
      end
    end

    # Raised when a configured payload codec fails to encode or decode a stored payload.
    #
    # @api public
    # @since 0.1.0
    class CodecError < Error; end
  end
end
