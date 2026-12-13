# frozen_string_literal: true

module Mankai
  module Sockets
    module SQL
      # Polls the messages table for new rows on the streams the hub listens to. One thread per
      # process, using its own connection pool so polling does not use the app's connections.
      # A stream only receives messages published after it started being watched.
      #
      # @api private
      # @since 0.1.0
      class Listener
        # @api private
        # @since 0.1.0
        MAX_BACKOFF = 5
        # @api private
        # @since 0.1.0
        INITIAL_BACKOFF = 0.1

        # @param db [Sequel::Database] the quiet pool
        # @param table [Symbol]
        # @param hashes [#call] returns the stream hashes currently watched
        # @param streams [#call] maps a hash back to the watched stream names with that hash
        # @param on_message [#call] receives a Broadcast
        #
        # @api private
        # @since 0.1.0
        def initialize(db:, table:, hashes:, streams:, on_message:, polling_interval:, batch_size:,
                       silence_polling:, instrumenter:)
          @db = db
          @table = table
          @hashes = hashes
          @streams = streams
          @on_message = on_message
          @polling_interval = polling_interval
          @batch_size = batch_size
          @silence_polling = silence_polling
          @instrumenter = instrumenter
          @last_id = 0
          @mark = 0
          @watched_from = {}
          @thread = nil
          @stopping = false
        end

        # @api private
        # @since 0.1.0
        def start
          return if @thread

          @last_id = max_id
          @mark = @last_id
          @watched_from = {}
          @stopping = false
          @thread = Thread.new { run }
        end

        # @api private
        # @since 0.1.0
        def stop
          @stopping = true
          @thread&.join
          @thread = nil
        end

        private

        # @api private
        # @since 0.1.0
        def run
          backoff = INITIAL_BACKOFF
          until @stopping
            begin
              tick
              backoff = INITIAL_BACKOFF
            rescue StandardError => exception
              @instrumenter.instrument(:error, exception: exception)
              sleep backoff
              backoff = [backoff * 2, MAX_BACKOFF].min
            end
            sleep @polling_interval
          end
        end

        # A stream only receives rows written after it started being watched: retained rows for
        # a stream nobody was listening to are never replayed. The highest id is read before the
        # watched streams, so a stream that first appears in this tick was subscribed after the
        # previous tick's mark, and every row published after the subscribe has a higher id.
        #
        # @api private
        # @since 0.1.0
        def tick
          mark = max_id
          watched = @hashes.call
          @watched_from = watched.to_h { |hash| [hash, @watched_from.fetch(hash, @mark)] }
          if watched.empty?
            @last_id = [@last_id, mark].max
          else
            poll(watched)
          end
          @mark = mark
        end

        # @api private
        # @since 0.1.0
        def max_id
          @db[@table].get(Sequel.function(:max, :id)).to_i
        end

        # @api private
        # @since 0.1.0
        def poll(hashes)
          rows = @db[@table]
            .where(Sequel[:id] > @last_id)
            .where(stream_hash: hashes)
            .order(:id).limit(@batch_size).all
          rows.each do |row|
            verify_and_deliver(row, hashes) if row[:id] > @watched_from.fetch(row[:stream_hash], 0)
            @last_id = row[:id]
          end
        end

        # A truncated digest can collide: only deliver when the stored stream name is one of the
        # watched names with that hash.
        #
        # @api private
        # @since 0.1.0
        def verify_and_deliver(row, hashes)
          hash = row[:stream_hash]
          return unless hashes.include?(hash)
          return unless Array(@streams.call(hash)).include?(row[:stream])

          @on_message.call(
            Mankai::Sockets::Broadcast.new(stream: row[:stream], id: row[:id], payload: row[:payload])
          )
        end
      end
    end
  end
end
