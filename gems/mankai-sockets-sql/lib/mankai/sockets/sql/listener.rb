# frozen_string_literal: true

module Mankai
  module Sockets
    module SQL
      # Polls the messages table for new rows on the streams the hub listens to. One thread per
      # process, using its own connection pool so polling does not use the app's connections.
      # A stream only receives messages published after it started being watched.
      #
      # Publishes join the caller's transaction, so a row can commit after rows with higher ids
      # were polled. Ids increase with each insert, so a row inserted after a poll has a higher id
      # than that poll's mark (the highest id it saw), however late it commits. Each poll therefore
      # re-reads the ids above the mark taken `late_commit_window` seconds ago, and delivers the
      # rows it hasn't delivered yet: a row whose transaction commits within the window of its
      # insert arrives once, possibly after rows with higher ids.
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
        # @param late_commit_window [Numeric] seconds a transaction may stay open after inserting
        #   its row and still have it delivered
        # @param monotonic [#call] returns monotonic seconds
        #
        # @api private
        # @since 0.1.0
        def initialize(db:, table:, hashes:, streams:, on_message:, polling_interval:, batch_size:,
                       silence_polling:, instrumenter:, late_commit_window: 5.0,
                       monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
          @db = db
          @table = table
          @hashes = hashes
          @streams = streams
          @on_message = on_message
          @polling_interval = polling_interval
          @batch_size = batch_size
          @silence_polling = silence_polling
          @instrumenter = instrumenter
          @late_commit_window = late_commit_window
          @monotonic = monotonic
          reset(0)
          @thread = nil
          @stopping = false
        end

        # @api private
        # @since 0.1.0
        def start
          return if @thread

          reset(max_id)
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

        # @api private
        # @since 0.1.0
        def reset(mark)
          # Every watched row up to @last_id has been fetched.
          @last_id = mark
          @mark = mark
          @watched_from = {}
          # Recent marks as [monotonic seconds, mark], oldest first.
          @marks = [[@monotonic.call, mark]]
          # Ids delivered above the read floor, so re-reading the window delivers each row once.
          @delivered = Set.new
        end

        # A stream only receives rows written after it started being watched: retained rows for
        # a stream nobody was listening to are never replayed. The highest id is read before the
        # watched streams, so a stream that first appears in this tick was subscribed after the
        # previous tick's mark, and every row published after the subscribe has a higher id.
        #
        # @api private
        # @since 0.1.0
        def tick
          now = @monotonic.call
          mark = max_id
          watched = @hashes.call
          @watched_from = watched.to_h { |hash| [hash, @watched_from.fetch(hash, @mark)] }
          remember(now, mark)
          floor = read_floor
          if watched.empty?
            @last_id = [@last_id, mark].max
          else
            poll(watched, floor)
          end
          @delivered.delete_if { |id| id <= floor }
          @mark = mark
        end

        # Keeps the newest mark at least late_commit_window old, and every mark after it.
        #
        # @api private
        # @since 0.1.0
        def remember(now, mark)
          @marks << [now, mark]
          @marks.shift while @marks.size > 1 && now - @marks[1][0] >= @late_commit_window
        end

        # Rows above the floor may still be new: they were inserted after the window's mark, or
        # haven't been fetched yet. The floor never decreases.
        #
        # @api private
        # @since 0.1.0
        def read_floor
          [@marks.first[1], @last_id].min
        end

        # @api private
        # @since 0.1.0
        def max_id
          @db[@table].get(Sequel.function(:max, :id)).to_i
        end

        # @api private
        # @since 0.1.0
        # Reads the ids above the floor first, through the [stream_hash, id] index, and fetches
        # payloads only for rows not delivered yet, at most batch_size of them.
        #
        # @api private
        # @since 0.1.0
        def poll(hashes, floor)
          seen = @db[@table].where(Sequel[:id] > floor).where(stream_hash: hashes).order(:id)
            .select_map([:id, :stream_hash])
          fresh = seen.filter_map do |id, hash|
            id if !@delivered.include?(id) && id > @watched_from.fetch(hash, 0)
          end
          batch = fresh.first(@batch_size)
          unless batch.empty?
            @db[@table].where(id: batch).order(:id).all.each { |row| verify_and_deliver(row, hashes) }
            @delivered.merge(batch)
          end
          advance(seen, fresh[batch.size])
        end

        # Moves @last_id past every row seen, or up to the first row left for the next poll.
        #
        # @api private
        # @since 0.1.0
        def advance(seen, first_unfetched)
          return if seen.empty?

          @last_id = [@last_id, first_unfetched ? first_unfetched - 1 : seen.last[0]].max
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
