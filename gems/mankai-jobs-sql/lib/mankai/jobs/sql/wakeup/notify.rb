# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      module Wakeup
        # PostgreSQL: the transaction that makes jobs ready sends one NOTIFY with their queues,
        # which PostgreSQL delivers on commit and drops on rollback. Each worker LISTENs on its
        # own connection, outside the pool.
        #
        # @api private
        # @since 0.2.0
        class Notify
          # PostgreSQL's payload limit is 8000 bytes; above this, the payload is empty ("any queue").
          #
          # @api private
          # @since 0.2.0
          MAX_PAYLOAD = 7000

          # @param channel [String] e.g. "jobs_ready"
          # @param connect [#call] opens a single-connection Sequel::Database
          #
          # @api private
          # @since 0.2.0
          def initialize(channel:, connect:)
            @channel = channel
            @connect = connect
          end

          # Sorted, comma-separated queue names; empty means any queue. Identical payloads in one
          # transaction are merged by PostgreSQL.
          #
          # @api private
          # @since 0.2.0
          def self.payload(queues)
            payload = queues.join(",")
            queues.any? { |queue| queue.include?(",") } || payload.bytesize > MAX_PAYLOAD ? "" : payload
          end

          # @api private
          # @since 0.2.0
          def self.queues(payload)
            payload.to_s.split(",")
          end

          # @api private
          # @since 0.2.0
          def signal(db, queues)
            db.get(Sequel.function(:pg_notify, @channel, self.class.payload(queues)))
          end

          # @api private
          # @since 0.2.0
          def listener(process_id:, events:)
            Receiver.new(channel: @channel, connect: @connect, process_id: process_id, events: events)
          end

          # @api private
          # @since 0.2.0
          class Receiver < Listener
            # @api private
            # @since 0.2.0
            MECHANISM = :notify
            # Seconds each wait lasts, so the thread notices #stop.
            #
            # @api private
            # @since 0.2.0
            TIMEOUT = 1

            # @api private
            # @since 0.2.0
            def initialize(channel:, **)
              super(**)
              @channel = channel
            end

            private

            # @api private
            # @since 0.2.0
            def listen(db, ready)
              options = {loop: method(:check), timeout: TIMEOUT, after_listen: ->(_) { ready.call }}
              db.listen(@channel, **options) { |*, payload| receive(Notify.queues(payload)) }
            end

            # Runs after each notification or timeout: stops on #stop, and raises when the
            # connection is gone so the listener reconnects.
            #
            # @api private
            # @since 0.2.0
            def check(connection)
              throw :stop if stopping?
              return unless connection.finished? || connection.status != PG::CONNECTION_OK

              raise Sequel::DatabaseDisconnectError, "listening connection lost"
            end
          end
        end
      end
    end
  end
end
