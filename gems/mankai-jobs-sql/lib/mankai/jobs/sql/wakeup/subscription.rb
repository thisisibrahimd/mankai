# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      module Wakeup
        # One worker's wake-ups: from its process's hub and, where the database has one, from a
        # listener that hears about other processes' jobs. Wakes the worker only for its queues.
        #
        # @api private
        # @since 0.2.0
        class Subscription
          # @param queues [Array<String>] the worker's queue patterns
          # @param hub [Hub, nil]
          # @param listener [#start, #stop, #healthy?, nil] started here, on its own thread
          # @param wake [#call] called when a matching wake-up arrives
          #
          # @api private
          # @since 0.2.0
          def initialize(queues:, hub:, listener:, wake:)
            @queues = queues
            @hub = hub
            @listener = listener
            @wake = wake
            @receiver = method(:receive)
            hub&.subscribe(@receiver)
            listener&.start(@receiver)
          end

          # Whether jobs made ready by other processes wake this worker. The hub alone doesn't
          # count: it only hears about this process.
          #
          # @api private
          # @since 0.2.0
          def cross_process?
            @listener&.healthy? || false
          end

          # @api private
          # @since 0.2.0
          def stop
            @hub&.unsubscribe(@receiver)
            @listener&.stop
          end

          private

          # An empty list means "any queue".
          #
          # @api private
          # @since 0.2.0
          def receive(names)
            @wake.call if names.empty? || names.any? { |name| QueuePatterns.any?(@queues, name) }
          end
        end
      end
    end
  end
end
