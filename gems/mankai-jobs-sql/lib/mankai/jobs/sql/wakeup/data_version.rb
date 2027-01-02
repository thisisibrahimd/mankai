# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      module Wakeup
        # SQLite: `PRAGMA data_version` changes on a connection whenever another connection, in
        # any process, commits a write. A watcher reads it on its own connection and wakes its
        # worker for every queue when it changes. Commits are their own signal.
        #
        # @api private
        # @since 0.2.0
        class DataVersion
          # @param connect [#call] opens a single-connection Sequel::Database on the same file
          #
          # @api private
          # @since 0.2.0
          def initialize(connect:, interval: Watcher::INTERVAL)
            @connect = connect
            @interval = interval
          end

          # @api private
          # @since 0.2.0
          def signal(_db, _queues)
            nil
          end

          # @api private
          # @since 0.2.0
          def listener(process_id:, events:)
            Watcher.new(connect: @connect, process_id: process_id, events: events, interval: @interval)
          end

          # @api private
          # @since 0.2.0
          class Watcher < Listener
            # @api private
            # @since 0.2.0
            MECHANISM = :data_version
            # Seconds between reads of data_version.
            #
            # @api private
            # @since 0.2.0
            INTERVAL = 0.05

            # @api private
            # @since 0.2.0
            def initialize(interval: INTERVAL, **)
              super(**)
              @interval = interval
            end

            private

            # data_version is per connection, so every read uses the same one.
            #
            # @api private
            # @since 0.2.0
            def listen(db, ready)
              db.synchronize do
                version = data_version(db)
                ready.call
                until stopping?
                  pause_sleeper&.sleep(@interval)
                  break if stopping?

                  latest = data_version(db)
                  receive([]) unless latest == version
                  version = latest
                end
              end
            end

            # @api private
            # @since 0.2.0
            def data_version(db)
              db.fetch("PRAGMA data_version").get(:data_version)
            end
          end
        end
      end
    end
  end
end
