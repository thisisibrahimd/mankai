# frozen_string_literal: true

module Mankai
  module Workflows
    # CNCF workflow run statuses and close reasons.
    #
    # @api public
    # @since 0.1.0
    module Status
      # @api public
      # @since 0.1.0
      PENDING = "pending"

      # @api public
      # @since 0.1.0
      RUNNING = "running"

      # @api public
      # @since 0.1.0
      WAITING = "waiting"

      # @api public
      # @since 0.1.0
      SUSPENDED = "suspended"

      # @api public
      # @since 0.1.0
      CANCELLED = "cancelled"

      # @api public
      # @since 0.1.0
      FAULTED = "faulted"

      # @api public
      # @since 0.1.0
      COMPLETED = "completed"

      # @api public
      # @since 0.1.0
      ALL = [PENDING, RUNNING, WAITING, SUSPENDED, CANCELLED, FAULTED, COMPLETED].freeze

      # @api public
      # @since 0.1.0
      OPEN = [PENDING, RUNNING, WAITING, SUSPENDED].freeze

      # @api public
      # @since 0.1.0
      CLOSED = [CANCELLED, FAULTED, COMPLETED].freeze

      # Close reasons recorded when a run reaches a closed status.
      #
      # @api public
      # @since 0.1.0
      CLOSE_REASONS = %w[
        completed
        continued_as_new
        cancelled
        terminated
        faulted
        timed_out
      ].freeze

      # @param status [String]
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def self.closed?(status)
        CLOSED.include?(status)
      end

      # @param status [String]
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def self.open?(status)
        OPEN.include?(status)
      end

      # @param status [String]
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def self.valid?(status)
        ALL.include?(status)
      end

      # @param reason [String]
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def self.valid_close_reason?(reason)
        CLOSE_REASONS.include?(reason)
      end
    end
  end
end
