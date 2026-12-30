# frozen_string_literal: true

require "digest"

module Mankai
  module Sockets
    module SQL
      # The Backend contract over a messages table. Publishes happen on the app's connection, so
      # they join the caller's transaction; polling uses a separate quiet pool opened lazily on
      # `#start` and rebuilt after a fork.
      #
      # @api public
      # @since 0.1.0
      class Backend
        # @api private
        # @since 0.1.0
        DEFAULT_TABLE = :sockets_messages

        # @api private
        # @since 0.1.0
        attr_reader :table, :options

        # @api private
        # @since 0.1.0
        def initialize(db:, table:, clock:, instrumenter:, options:, quiet_db: nil)
          @db = db
          @table = table
          @clock = clock
          @instrumenter = instrumenter
          @options = options
          @listeners = {}
          # Watched stream names by their hash, kept up to date so polling never rehashes names.
          @names_by_hash = {}
          @mutex = Mutex.new
          @writes = 0
          @pid = nil
          @injected_quiet_db = quiet_db
          @quiet_db = quiet_db
          @trimmer = Trimmer.new(
            db: db, table: table, retention: options[:retention],
            batch_size: options[:trim_batch_size], clock: clock,
            instrumenter: instrumenter, mode: options[:trim]
          )
        end

        # Inserts a message and returns its id. Works before #start.
        #
        # @api public
        # @since 0.1.0
        def publish(stream_name, payload)
          id = @db[@table].insert(
            stream_hash: self.class.stream_hash(stream_name),
            stream: stream_name,
            payload: payload,
            created_at: @clock.call
          )
          count_writes
          id
        end

        # @api public
        # @since 0.1.0
        def subscribe(stream_name, listener)
          @mutex.synchronize do
            unless @listeners.key?(stream_name)
              names = @names_by_hash[self.class.stream_hash(stream_name)] ||= []
              names << stream_name
            end
            (@listeners[stream_name] ||= {})[listener] = true
          end
        end

        # @api public
        # @since 0.1.0
        def unsubscribe(stream_name, listener)
          @mutex.synchronize do
            listeners = @listeners[stream_name]
            next unless listeners

            listeners.delete(listener)
            forget(stream_name) if listeners.empty?
          end
        end

        # Starts the listener and trimmer in this process. Idempotent per process; objects from
        # a parent process are dropped rather than stopped.
        #
        # @api public
        # @since 0.1.0
        def start
          @mutex.synchronize do
            next if @pid == Process.pid

            @pid = Process.pid
            @quiet_db = build_quiet_db
            @listener = build_listener
            @trimmer.start
            @listener.start
          end
        end

        # @api public
        # @since 0.1.0
        def stop
          listener, quiet_db = @mutex.synchronize do
            @pid = nil
            current_listener = @listener
            @listener = nil
            current_quiet = @quiet_db
            @quiet_db = @injected_quiet_db
            [current_listener, current_quiet]
          end
          # Stopped outside the lock: a poll in progress takes it to read the watched streams, so
          # joining the listener while holding it would wait forever.
          listener&.stop
          @trimmer.stop
          quiet_db.disconnect if quiet_db && !quiet_db.equal?(@db)
        end

        # Runs a trim now.
        #
        # @api public
        # @since 0.1.0
        def trim
          @trimmer.delete_old
        end

        # @api private
        # @since 0.1.0
        def self.stream_hash(stream)
          Digest::SHA256.digest(stream.to_s).unpack1("q>")
        end

        private

        # @api private
        # @since 0.1.0
        def build_quiet_db
          return @injected_quiet_db if @injected_quiet_db
          return @db unless @options[:silence_polling]

          Factory.quiet_copy(@db)
        end

        # @api private
        # @since 0.1.0
        def build_listener
          Listener.new(
            db: @quiet_db,
            table: @table,
            hashes: -> { @mutex.synchronize { @names_by_hash.keys } },
            streams: ->(hash) { @mutex.synchronize { @names_by_hash.fetch(hash, []).dup } },
            on_message: ->(broadcast) { deliver(broadcast) },
            polling_interval: @options[:polling_interval],
            late_commit_window: @options[:late_commit_window],
            batch_size: @options[:batch_size],
            silence_polling: @options[:silence_polling],
            instrumenter: @instrumenter
          )
        end

        # Stops watching a stream nobody listens to. Called with the mutex held.
        #
        # @api private
        # @since 0.1.0
        def forget(stream_name)
          @listeners.delete(stream_name)
          hash = self.class.stream_hash(stream_name)
          names = @names_by_hash[hash]
          names.delete(stream_name)
          @names_by_hash.delete(hash) if names.empty?
        end

        # @api private
        # @since 0.1.0
        def deliver(broadcast)
          listeners = @mutex.synchronize { (@listeners[broadcast.stream] || {}).keys }
          listeners.each { |listener| listener.call(broadcast) }
        end

        # @api private
        # @since 0.1.0
        def count_writes
          return if @options[:trim_every] <= 0 || @options[:retention] <= 0

          should_trim = @mutex.synchronize do
            @writes += 1
            if @writes >= @options[:trim_every]
              @writes = 0
              true
            else
              false
            end
          end
          @trimmer.call if should_trim
        end
      end
    end
  end
end
