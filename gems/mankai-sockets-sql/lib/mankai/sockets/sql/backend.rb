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
          @listener = nil
          @starting_pid = nil
          @start_cv = ConditionVariable.new
          @cv_pid = Process.pid
          @generation = 0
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
          pid = Process.pid
          generation = claim_start(pid)
          return unless generation

          start_components(pid, generation)
          nil
        end

        # @api public
        # @since 0.1.0
        def stop
          listener, quiet_db = detach_for_stop(Process.pid)
          # Stopped outside the lock: a poll in progress takes it to read the watched streams, so
          # joining the listener while holding it would wait forever.
          stop_resources(listener, quiet_db)
          nil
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
        # @since 0.1.1
        def claim_start(pid)
          @mutex.synchronize do
            reset_fork_state(pid)
            return if @pid == pid

            initial_gen = @generation
            @start_cv.wait(@mutex) while @starting_pid == pid && @generation == initial_gen
            return if @pid == pid || @generation != initial_gen

            @starting_pid = pid
            @generation
          end
        end

        # @api private
        # @since 0.1.1
        def start_components(pid, generation)
          quiet_db = build_quiet_db
          return if stale_generation?(generation)

          listener = build_listener(quiet_db)
          listener.start
          return if stale_generation?(generation)

          @trimmer.start
          trimmer_started = true
          committed = commit_start(pid, generation, listener, quiet_db)
        ensure
          abort_start(pid, listener, quiet_db, trimmer_started) unless committed
        end

        # @api private
        # @since 0.1.1
        def stale_generation?(generation)
          @mutex.synchronize { @generation != generation }
        end

        # @api private
        # @since 0.1.1
        def commit_start(pid, generation, listener, quiet_db)
          @mutex.synchronize do
            return false unless @generation == generation

            @quiet_db = quiet_db
            @listener = listener
            @pid = pid
            @starting_pid = nil if @starting_pid == pid
            @start_cv.broadcast
            true
          end
        end

        # @api private
        # @since 0.1.1
        def abort_start(pid, listener, quiet_db, trimmer_started)
          rollback_start(listener, quiet_db, trimmer_started)
        ensure
          release_start(pid)
        end

        # @api private
        # @since 0.1.1
        def release_start(pid)
          @mutex.synchronize do
            return unless @starting_pid == pid

            @starting_pid = nil
            @start_cv.broadcast
          end
        end

        # @api private
        # @since 0.1.1
        def detach_for_stop(pid)
          @mutex.synchronize do
            @generation += 1
            reset_cv_if_forked(pid)
            owned = @pid == pid
            current_listener = owned ? @listener : nil
            current_quiet = owned ? @quiet_db : nil
            @pid = nil
            @listener = nil
            @quiet_db = @injected_quiet_db
            @start_cv.broadcast
            [current_listener, current_quiet]
          end
        end

        # @api private
        # @since 0.1.1
        def reset_fork_state(pid)
          reset_cv_if_forked(pid)
          @starting_pid = nil if @starting_pid && @starting_pid != pid
          return unless @pid && @pid != pid

          @pid = nil
          @listener = nil
          @quiet_db = @injected_quiet_db
        end

        # @api private
        # @since 0.1.1
        def reset_cv_if_forked(pid)
          return if @cv_pid == pid

          @starting_pid = nil
          @start_cv = ConditionVariable.new
          @cv_pid = pid
        end

        # @api private
        # @since 0.1.1
        def stop_resources(listener, quiet_db)
          listener&.stop
        ensure
          stop_trimmer_and_disconnect(quiet_db)
        end

        # @api private
        # @since 0.1.1
        def stop_trimmer_and_disconnect(quiet_db)
          @trimmer.stop
        ensure
          disconnect_if_owned(quiet_db)
        end

        # @api private
        # @since 0.1.1
        def rollback_start(listener, quiet_db, trimmer_started)
          safe_cleanup { listener&.stop }
          safe_cleanup { @trimmer.stop } if trimmer_started
          safe_cleanup { disconnect_if_owned(quiet_db) }
        end

        # @api private
        # @since 0.1.1
        def safe_cleanup
          yield
        rescue StandardError => exception
          @instrumenter.instrument(:error, exception: exception)
        end

        # @api private
        # @since 0.1.1
        def disconnect_if_owned(quiet_db)
          quiet_db.disconnect if owned_quiet_db?(quiet_db)
        end

        # @api private
        # @since 0.1.1
        def owned_quiet_db?(quiet_db)
          !quiet_db.nil? && !quiet_db.equal?(@db) && !quiet_db.equal?(@injected_quiet_db)
        end

        # @api private
        # @since 0.1.0
        def build_quiet_db
          return @injected_quiet_db if @injected_quiet_db
          return @db unless @options[:silence_polling]

          Factory.quiet_copy(@db)
        end

        # @api private
        # @since 0.1.0
        def build_listener(quiet_db)
          Listener.new(
            db: quiet_db,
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
