# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      module Wakeup
        # Wakes workers in this process when jobs made ready in this process commit. A backend owns
        # one hub and hands it to its stores and workers.
        #
        # @api private
        # @since 0.2.0
        class Hub
          # @api private
          # @since 0.2.0
          def initialize
            @mutex = Mutex.new
            @pid = Process.pid
            @subscribers = []
          end

          # Delivers after the transaction on `db` commits, or at once outside a transaction. A
          # rolled-back transaction delivers nothing.
          #
          # @api private
          # @since 0.2.0
          def signal(db, queues)
            db.after_commit { deliver(queues) }
          end

          # @param subscriber [#call] called with the queue names
          #
          # @api private
          # @since 0.2.0
          def subscribe(subscriber)
            @mutex.synchronize do
              reset_if_forked
              @subscribers += [subscriber]
            end
          end

          # @api private
          # @since 0.2.0
          def unsubscribe(subscriber)
            @mutex.synchronize do
              reset_if_forked
              @subscribers -= [subscriber]
            end
          end

          private

          # @api private
          # @since 0.2.0
          def deliver(queues)
            subscribers = @mutex.synchronize do
              reset_if_forked
              @subscribers.dup
            end
            subscribers.each { |subscriber| subscriber.call(queues) }
          end

          # @api private
          # @since 0.3.0
          def reset_if_forked
            return if @pid == Process.pid

            @pid = Process.pid
            @subscribers = []
          end
        end
      end
    end
  end
end
