# frozen_string_literal: true

module Mankai
  module Jobs
    # Publishes events on a dry-monitor notifications bus, such as a Hanami app's "notifications"
    # component. Without a bus, events are skipped.
    #
    # Events (each "mankai.jobs.<name>"):
    #   enqueue       envelope:              around pushing one job
    #   enqueue_many  envelopes:             around pushing several jobs
    #   perform       envelope:, job:        around running a job (with exception: if it raised)
    #   retry         envelope:, outcome:    a run ended and the job will be retried
    #   snooze        envelope:, outcome:    the job asked to run again later (no attempt used)
    #   discard       envelope:, outcome:    the job was discarded
    #   fail          envelope:, outcome:    the job failed for good
    #   hung          envelope:, running_for:, time_limit:, backtrace:
    #                                        a run is still going long after it should have ended
    #
    # All of them are registered when the instrumenter is built (when the provider starts), so
    # subscribers can find them before they first fire. Backends that publish their own events
    # with #instrument register them up front with #register, too.
    #
    # @api private
    # @since 0.1.0
    class Instrumenter
      # @api private
      # @since 0.1.0
      PREFIX = "mankai.jobs"
      # @api private
      # @since 0.1.0
      EVENTS = %i[enqueue enqueue_many perform retry snooze discard fail hung].freeze

      # @api private
      # @since 0.1.0
      attr_reader :notifications

      # @api private
      # @since 0.1.0
      def initialize(notifications = nil, events: EVENTS)
        @notifications = notifications
        @mutex = Mutex.new
        @registered = Set.new
        register(*events)
      end

      # @api private
      # @since 0.1.0
      def register(*events)
        return self unless notifications

        @mutex.synchronize do
          events.each do |event|
            id = event_id(event)
            next if @registered.include?(id)

            notifications.register_event(id)
            @registered << id
          end
        end
        self
      end

      # Runs the block (if any) inside the event, returning the block's result.
      #
      # @api private
      # @since 0.1.0
      def instrument(event, **payload, &block)
        return (block ? yield(payload) : nil) unless notifications

        register(event)
        return notifications.instrument(event_id(event), payload) unless block

        block_error = nil
        begin
          notifications.instrument(event_id(event), payload) do |event_payload|
            block.arity.zero? ? yield : yield(event_payload)
          rescue Exception => exception # rubocop:disable Lint/RescueException
            block_error = exception
            raise
          end
        rescue Exception # rubocop:disable Lint/RescueException
          publish_error(event, payload, block_error) if block_error
          raise
        end
      end

      # @api private
      # @since 0.3.0
      def publish_error(event, payload, exception)
        # dry-monitor skips the event when the block raises; publish it with the error instead.
        notifications.instrument(event_id(event), payload.merge(exception: exception))
      rescue StandardError
        nil
      end
      private :publish_error

      # @api private
      # @since 0.1.0
      def event_id(event)
        :"#{PREFIX}.#{event}"
      end

      # @api private
      # @since 0.1.0
      NULL = new(nil)
    end
  end
end
