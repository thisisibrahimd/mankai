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
          @mutex = Mutex.new
          @cv = ConditionVariable.new
          @pid = Process.pid
          reset(0)
          @thread = nil
          @starting = false
          @stopping = false
        end

        # @api private
        # @since 0.1.0
        def start
          claimed = false
          @mutex.synchronize do
            reset_if_forked
            @cv.wait(@mutex) while @starting || (@stopping && @thread)
            return if @thread

            @starting = true
            @stopping = false
            claimed = true
          end

          initial_mark = max_id
          @mutex.synchronize do
            return if @stopping

            reset(initial_mark)
            @thread = Thread.new { run }
          end
        ensure
          if claimed
            @mutex.synchronize do
              @starting = false
              @cv.broadcast
            end
          end
        end

        # @api private
        # @since 0.1.0
        def stop
          thread = @mutex.synchronize do
            reset_if_forked
            loop do
              @stopping = true
              @cv.broadcast
              break unless @starting

              @cv.wait(@mutex)
            end
            @thread
          end
          thread.join if thread && thread != Thread.current
        end

        private

        # @api private
        # @since 0.1.1
        def reset_if_forked
          pid = Process.pid
          return if @pid == pid

          @cv = ConditionVariable.new
          @thread = nil
          @starting = false
          @stopping = false
          @pid = pid
        end

        # @api private
        # @since 0.1.1
        def stopping?
          @mutex.synchronize { @stopping }
        end

        # @api private
        # @since 0.1.1
        def wait_interval(seconds)
          return if seconds <= 0

          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
          @mutex.synchronize do
            until @stopping
              remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
              break if remaining <= 0

              @cv.wait(@mutex, remaining)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def run
          backoff = INITIAL_BACKOFF
          until stopping?
            begin
              tick
              backoff = INITIAL_BACKOFF
            rescue StandardError => exception
              @instrumenter.instrument(:error, exception: exception)
              wait_interval(backoff)
              backoff = [backoff * 2, MAX_BACKOFF].min
              next
            end
            wait_interval(@polling_interval)
          end
        ensure
          @mutex.synchronize do
            @thread = nil if @thread.equal?(Thread.current)
            @cv.broadcast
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
          mark = [@mark, max_id].max
          watched = @hashes.call
          @watched_from = watched.to_h { |hash| [hash, @watched_from.fetch(hash, @mark)] }
          remember(now, mark)
          floor = read_floor
          if watched.empty?
            @last_id = [@last_id, mark].max
          else
            poll(watched, floor, mark)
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

        # Reads the ids above the floor in bounded pages through the [stream_hash, id] index, and
        # fetches payloads only for rows not delivered yet, at most batch_size of them.
        #
        # @api private
        # @since 0.1.0
        def poll(hashes, floor, mark)
          fresh, first_unfetched, stopped = fetch_fresh_ids(hashes, floor)
          return if stopped

          deliver_batch(fresh, hashes) unless fresh.empty?
          advance(mark, first_unfetched)
        end

        # @api private
        # @since 0.1.1
        def fetch_fresh_ids(hashes, floor)
          fresh = []
          first_unfetched = nil
          cursor = floor
          page_limit = @batch_size + 1

          loop do
            return [fresh, first_unfetched, true] if stopping?

            page = @db[@table]
              .where(Sequel[:id] > cursor)
              .where(stream_hash: hashes)
              .order(:id)
              .limit(page_limit)
              .select_map([:id, :stream_hash])
            break if page.empty?

            first_unfetched = collect_fresh_ids(page, fresh)
            break if first_unfetched || page.size < page_limit

            if fresh.size >= @batch_size
              first_unfetched = page.last[0] + 1
              break
            end

            cursor = page.last[0]
          end

          [fresh, first_unfetched, false]
        end

        # @api private
        # @since 0.1.1
        def collect_fresh_ids(page, fresh)
          page.each do |id, hash|
            next if @delivered.include?(id) || id <= @watched_from.fetch(hash, 0)

            return id if fresh.size >= @batch_size

            fresh << id
          end
          nil
        end

        # @api private
        # @since 0.1.1
        def deliver_batch(batch, hashes)
          rows = @db[@table].where(id: batch).order(:id).all
          rows.each do |row|
            @delivered.add(row[:id])
            deliver_row(row, hashes)
          end
          @delivered.merge(batch)
        end

        # @api private
        # @since 0.1.1
        def deliver_row(row, hashes)
          verify_and_deliver(row, hashes)
        rescue StandardError => exception
          @instrumenter.instrument(:error, exception: exception)
        end

        # Moves @last_id up to the first row left for the next poll, or to mark when caught up.
        #
        # @api private
        # @since 0.1.0
        def advance(mark, first_unfetched)
          target = first_unfetched ? [mark, first_unfetched - 1].min : mark
          @last_id = [@last_id, target].max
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
