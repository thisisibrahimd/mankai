# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Wakes idle workers when jobs become ready, so they don't wait for their next poll.
      #
      # @api private
      # @since 0.2.0
      module Wakeup
        # A backend's wake-up mechanism: the store signals it when jobs become ready, and each
        # worker listens to it.
        #
        # @api private
        # @since 0.2.0
        class Mechanism
          # @param hub [Hub, nil] wakes workers in this process
          # @param remote [#signal, #listener, nil] wakes workers in other processes
          #
          # @api private
          # @since 0.2.0
          def initialize(hub: nil, remote: nil)
            @hub = hub
            @remote = remote
          end

          # Called inside the transaction that made jobs ready on `db`.
          #
          # @param queues [Array<String>] sorted, distinct queue names
          #
          # @api private
          # @since 0.2.0
          def signal(db, queues)
            @hub&.signal(db, queues)
            @remote&.signal(db, queues)
          end

          # Starts a worker's wake-ups. Call it in the worker's own process, after any fork: a
          # remote listener opens a connection and starts a thread.
          #
          # @param events [#event] publishes "mankai.jobs.sql.<name>"
          # @param wake [#call] called when a job on one of `queues` becomes ready
          # @return [Subscription]
          #
          # @api private
          # @since 0.2.0
          def listen(queues, process_id:, events:, wake:)
            Subscription.new(
              queues: queues, hub: @hub, wake: wake,
              listener: @remote&.listener(process_id: process_id, events: events)
            )
          end
        end

        # Wakes nobody: workers find jobs by polling.
        #
        # @api private
        # @since 0.2.0
        NONE = Mechanism.new
      end
    end
  end
end
