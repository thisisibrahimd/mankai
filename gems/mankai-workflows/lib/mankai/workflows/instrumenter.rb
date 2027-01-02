# frozen_string_literal: true

module Mankai
  module Workflows
    # Publishes workflow lifecycle notifications on a `dry-monitor` notifications bus.
    #
    # All 19 events are registered up front so apps can subscribe after `prepare` and before
    # `start`. When no notifications bus is configured, {NULL} skips payload construction
    # completely. Payloads never include raw workflow inputs, activity inputs/results, signal data,
    # or secrets.
    #
    # @api private
    # @since 0.1.0
    class Instrumenter
      # @api private
      # @since 0.1.0
      PREFIX = "mankai.workflows"

      # All lifecycle events published under `mankai.workflows.*`.
      #
      # @api private
      # @since 0.1.0
      EVENTS = %w[
        workflow.started
        workflow.completed
        workflow.faulted
        workflow.cancelled
        workflow.suspended
        workflow.resumed
        workflow.status_changed
        activity.scheduled
        activity.started
        activity.retried
        activity.completed
        activity.faulted
        activity.timed_out
        activity.cancelled
        signal.received
        timer.fired
        non_determinism
        history.large
        custom
      ].freeze

      # @return [Object, nil]
      #
      # @api private
      # @since 0.1.0
      attr_reader :notifications

      # @param notifications [Object, nil] dry-monitor notifications bus
      #
      # @api private
      # @since 0.1.0
      def initialize(notifications = nil)
        @notifications = notifications
        @mutex = Mutex.new
        @registered = Set.new
        register_all if notifications
      end

      # Registers every declared `mankai.workflows.*` event on the bus, thread-safely.
      #
      # @return [void]
      #
      # @api private
      # @since 0.1.0
      def register_all
        return unless @notifications

        EVENTS.each { |event| register(event) }
      end

      # Thread-safely registers `event` on the underlying notifications bus once.
      #
      # @param event [String, Symbol]
      # @return [Symbol]
      #
      # @api private
      # @since 0.1.0
      def register(event)
        id = :"#{PREFIX}.#{event}"
        return id unless @notifications

        @mutex.synchronize do
          unless @registered.include?(id)
            @notifications.register_event(id)
            @registered << id
          end
        end
        id
      end

      # Publishes an event. When a block is given and no notifications bus is configured, the block
      # is not called, skipping payload construction entirely.
      #
      # @param event [String, Symbol]
      # @param payload [Hash, nil]
      # @return [void]
      #
      # @api private
      # @since 0.1.0
      def publish(event, payload = nil)
        return unless @notifications

        id = register(event)
        data = block_given? ? yield : (payload || {})
        @notifications.instrument(id, data)
      end

      # Instruments a block with monotonic elapsed duration (`duration_ms`), skipping overhead
      # when no notifications bus is configured.
      #
      # @param event [String, Symbol]
      # @param payload [Hash]
      # @return [Object]
      #
      # @api private
      # @since 0.1.0
      def instrument(event, payload = {})
        return yield(payload) if block_given? && !@notifications
        return unless @notifications

        id = register(event)
        return @notifications.instrument(id, payload) unless block_given?

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = yield(payload)
        elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000.0).round(3)
        @notifications.instrument(id, payload.merge(duration_ms: elapsed_ms))
        result
      end

      # Zero-cost null instrumenter used when no notifications bus is configured.
      #
      # @api private
      # @since 0.1.0
      NULL = new(nil)
    end
  end
end
