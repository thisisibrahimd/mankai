# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      module Wakeup
        # Hears about jobs that other processes make ready, on a thread with its own database
        # connection. When the connection fails, it reports the loss, reconnects with backoff and
        # reports when it works again. Subclasses implement #listen.
        #
        # @api private
        # @since 0.2.0
        class Listener
          # Seconds to wait before the first reconnect; doubles up to MAX_BACKOFF.
          #
          # @api private
          # @since 0.2.0
          MIN_BACKOFF = 1
          # @api private
          # @since 0.2.0
          MAX_BACKOFF = 30
          # Seconds #stop waits for the thread, which may be stuck opening a connection.
          #
          # @api private
          # @since 0.2.0
          STOP_TIMEOUT = 5

          # @param connect [#call] opens the listener's own single-connection Sequel::Database
          # @param events [#event] publishes "mankai.jobs.sql.<name>"
          #
          # @api private
          # @since 0.2.0
          def initialize(connect:, process_id:, events:, min_backoff: MIN_BACKOFF, stop_timeout: STOP_TIMEOUT)
            @connect = connect
            @process_id = process_id
            @events = events
            @min_backoff = min_backoff
            @stop_timeout = stop_timeout
            @mutex = Mutex.new
            @healthy = false
            @lost = false
            @stopping = false
            @receiver = nil
            @pause = nil
            @thread = nil
          end

          # @param receiver [#call] called with the queue names of each wake-up ([] means any)
          #
          # @api private
          # @since 0.2.0
          def start(receiver)
            @mutex.synchronize do
              return self if @thread || @stopping

              pause = Runtime::Sleeper.new
              @receiver = receiver
              @pause = pause
              begin
                @thread = Thread.new { run }
              rescue StandardError
                @pause = nil
                @receiver = nil
                pause.close
                raise
              end
            end
            self
          end

          # @api private
          # @since 0.2.0
          def healthy?
            @mutex.synchronize { @healthy }
          end

          # @api private
          # @since 0.2.0
          def stop
            pause, thread = @mutex.synchronize do
              @stopping = true
              @healthy = false
              [@pause, @thread]
            end
            pause&.wake_up
            thread&.join(@stop_timeout)
            pause&.close if thread.nil?
          end

          private

          # Opens a connection, listens until stopping or until it fails, and starts over.
          #
          # @api private
          # @since 0.2.0
          def run
            @backoff = @min_backoff
            until stopping?
              begin
                db = @connect.call
                if stopping?
                  safely_disconnect(db)
                  break
                end
                listen_on(db)
              rescue StandardError => exception
                break if stopping?

                lost(exception)
                pause_sleeper&.sleep(@backoff)
                break if stopping?

                @backoff = [@backoff * 2, MAX_BACKOFF].min
              end
            end
          ensure
            @mutex.synchronize { @healthy = false }
            pause_sleeper&.close
          end

          # @api private
          # @since 0.2.0
          def listen_on(db)
            listen(db, -> { listening })
          ensure
            safely_disconnect(db)
          end

          # @api private
          # @since 0.3.0
          def safely_disconnect(db)
            db.disconnect if db.respond_to?(:disconnect)
          rescue StandardError
            nil
          end

          # @api private
          # @since 0.3.0
          def pause_sleeper
            @mutex.synchronize { @pause }
          end

          # Waits for wake-ups on `db` and passes them to #receive until #stopping? is true. Calls
          # `ready` once it's listening. Raises when the connection fails.
          #
          # @api private
          # @since 0.2.0
          def listen(_db, _ready)
            raise NotImplementedError
          end

          # @api private
          # @since 0.2.0
          def receive(queues)
            receiver = @mutex.synchronize { @receiver }
            receiver&.call(queues)
          end

          # @api private
          # @since 0.2.0
          def stopping?
            @mutex.synchronize { @stopping }
          end

          # A working connection starts the next outage's backoff from the shortest wait again.
          #
          # @api private
          # @since 0.2.0
          def listening
            was_lost = @mutex.synchronize do
              return if @stopping

              previously_lost = @lost
              @lost = false
              @healthy = true
              previously_lost
            end
            @backoff = @min_backoff
            safely { event(:wakeup_restored) } if was_lost
          end

          # Reported once per outage, not on every failed reconnect. Losing a working connection
          # wakes the worker, which may be sleeping for fallback_polling_interval: it then polls every
          # polling_interval until the listener works again, and finds jobs whose wake-ups were lost.
          #
          # @api private
          # @since 0.2.0
          def lost(error)
            was_healthy, should_report = @mutex.synchronize do
              return if @stopping

              previously_healthy = @healthy
              previously_lost = @lost
              @healthy = false
              @lost = true
              [previously_healthy, !previously_lost]
            end
            safely { event(:wakeup_lost, error: error.class.name) } if should_report
            safely { receive([]) } if was_healthy
          end

          # @api private
          # @since 0.3.0
          def safely
            yield
          rescue StandardError
            nil
          end

          # @api private
          # @since 0.2.0
          def event(name, **payload)
            @events.event(name, process_id: @process_id, mechanism: self.class::MECHANISM, **payload)
          end
        end
      end
    end
  end
end
