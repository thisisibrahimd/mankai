# frozen_string_literal: true

require "digest"
require "securerandom"

module Mankai
  module Workflows
    # Thread-local execution context for a running activity attempt, providing monotonic throttled
    # heartbeats, progress resume (`heartbeat_details`), cooperative cancellation checks, and
    # one-time async completion tokens.
    #
    # Never holds its internal mutex across database I/O.
    #
    # @api public
    # @since 0.1.0
    class ActivityContext
      # Thread-local key for the active activity execution context.
      #
      # @api private
      # @since 0.1.0
      THREAD_KEY = :mankai_workflows_activity_context

      # Default heartbeat throttle interval in seconds when `heartbeat_timeout` is unset.
      #
      # @api private
      # @since 0.1.0
      DEFAULT_THROTTLE_SECONDS = 1.0

      # Immutable metadata describing the current activity attempt.
      #
      # @api public
      # @since 0.1.0
      Info = Data.define(
        :workflow_id,
        :run_id,
        :seq,
        :attempt,
        :key,
        :scheduled_at,
        :started_at,
        :heartbeat_timeout,
        :metadata
      )

      class << self
        # Returns the active {ActivityContext} for the current thread, or raises {IllegalCallError}.
        #
        # @return [ActivityContext]
        # @raise [Mankai::Workflows::IllegalCallError]
        #
        # @api private
        # @since 0.1.0
        def current!
          ctx = Thread.current[THREAD_KEY]
          return ctx if ctx

          raise IllegalCallError, "Activity helpers may only be called while an activity is executing"
        end

        # Binds `context` to the current thread for the duration of the block.
        #
        # @param context [ActivityContext]
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def with_current(context)
          previous = Thread.current[THREAD_KEY]
          Thread.current[THREAD_KEY] = context
          yield
        ensure
          Thread.current[THREAD_KEY] = previous
        end
      end

      # @return [Info]
      #
      # @api public
      # @since 0.1.0
      attr_reader :info

      # @param workflow_id [String]
      # @param record [Store::ActivityRecord]
      # @param store [Store]
      # @param clock [#call]
      # @param monotonic_clock [#call]
      # @param heartbeat_timeout [Float, nil]
      # @param metadata [Hash]
      #
      # @api private
      # @since 0.1.0
      def initialize(
        workflow_id:,
        record:,
        store:,
        clock:,
        monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
        heartbeat_timeout: nil,
        metadata: {}
      )
        @workflow_id = workflow_id
        @record = record
        @store = store
        @clock = clock
        @monotonic_clock = monotonic_clock
        @heartbeat_timeout = heartbeat_timeout
        @throttle_interval = if heartbeat_timeout
                               [heartbeat_timeout / 4.0,
                                DEFAULT_THROTTLE_SECONDS].min
                             else
                               DEFAULT_THROTTLE_SECONDS
                             end
        @mutex = Mutex.new
        @last_flush_mono = nil
        @last_details = Values.deep_freeze(record.heartbeat_details)
        @details_dirty = false
        @async_completion = false
        @token_issued = false
        @info = Info.new(
          workflow_id: workflow_id.dup.freeze,
          run_id: record.run_id,
          seq: record.seq,
          attempt: record.attempt,
          key: record.key,
          scheduled_at: record.scheduled_at,
          started_at: record.started_at,
          heartbeat_timeout: heartbeat_timeout,
          metadata: Values.deep_freeze(metadata || {})
        )
      end

      # @return [Object] last recorded heartbeat details (from previous or current attempt)
      #
      # @api public
      # @since 0.1.0
      def heartbeat_details
        @mutex.synchronize { Values.deep_dup(@last_details) }
      end

      # @return [Boolean] whether this attempt opted into async completion
      #
      # @api private
      # @since 0.1.0
      def async_completion?
        @mutex.synchronize { @async_completion }
      end

      # Reports liveness and optional size-capped JSON progress details, throttled via
      # `Process::CLOCK_MONOTONIC` without ever holding a mutex across store/DB I/O.
      #
      # Raises {CancelledError} if the owning workflow or cancellation scope was cancelled.
      #
      # @param details [Object] JSON-safe progress details
      # @param force [Boolean] bypass throttle interval when true
      # @return [nil]
      # @raise [Mankai::Workflows::CancelledError]
      # @raise [ArgumentError] when `details` is not valid size-capped JSON
      #
      # @api public
      # @since 0.1.0
      def heartbeat(details = Store::UNSET, force: false)
        raise IllegalCallError, "heartbeats are not supported inside local activities" if @store.nil?

        normalized = validate_details!(details)
        now_mono = @monotonic_clock.call
        should_flush, flush_details, omit_details = record_heartbeat_state(details, normalized, now_mono, force)
        return nil unless should_flush

        flush_heartbeat(flush_details, omit_details)
        nil
      end

      # Issues a one-time 256-bit base64url completion token, persists only its SHA-256 digest
      # on the activity row, and marks this attempt for async completion via
      # `Client#complete_activity` or `Client#fail_activity`.
      #
      # @return [String] raw completion token (handed out once)
      # @raise [Mankai::Workflows::Error] if already issued or attempt is no longer running
      #
      # @api public
      # @since 0.1.0
      def async_completion!
        raise IllegalCallError, "async_completion! is not supported inside local activities" if @store.nil?

        @mutex.synchronize do
          raise Error, "Async completion token has already been issued for this attempt" if @token_issued

          @token_issued = true
        end

        token = SecureRandom.urlsafe_base64(32, false)
        digest = Digest::SHA256.hexdigest(token)
        stored = persist_completion_token_digest(digest)
        unless stored
          @mutex.synchronize { @token_issued = false }
          raise Error, "Could not register async completion token for attempt #{@record.attempt}"
        end

        @mutex.synchronize { @async_completion = true }
        token
      end

      private

      # @api private
      # @since 0.1.0
      def persist_completion_token_digest(digest)
        @store.set_activity_completion_token(
          run_id: @record.run_id,
          seq: @record.seq,
          attempt: @record.attempt,
          token_digest: digest
        )
      rescue StandardError
        @mutex.synchronize { @token_issued = false }
        raise
      end

      # @api private
      # @since 0.1.0
      def record_heartbeat_state(details, normalized, now_mono, force)
        @mutex.synchronize do
          unless details.equal?(Store::UNSET)
            @last_details = Values.deep_freeze(normalized)
            @details_dirty = true
          end
          unless force || @last_flush_mono.nil? || (now_mono - @last_flush_mono) >= @throttle_interval
            next [false, Store::UNSET, true]
          end

          @last_flush_mono = now_mono
          include_details = !details.equal?(Store::UNSET) || @details_dirty
          @details_dirty = false
          [true, include_details ? Values.deep_dup(@last_details) : Store::UNSET, !include_details]
        end
      end

      # @api private
      # @since 0.1.0
      def validate_details!(details)
        return Store::UNSET if details.equal?(Store::UNSET)

        validated = Values.validate_and_normalize(
          details, label: "heartbeat details", max_bytes: Values::MAX_PAYLOAD_BYTES
        )
        return validated.value! if validated.success?

        raise ArgumentError, validated.failure.detail
      end

      # @api private
      # @since 0.1.0
      def flush_heartbeat(normalized, omit_details)
        kwargs = {
          run_id: @record.run_id,
          seq: @record.seq,
          attempt: @record.attempt,
          heartbeat_at: @clock.call
        }
        kwargs[:details] = normalized unless omit_details
        result = @store.record_activity_heartbeat(**kwargs)
        raise CancelledError, "Activity cancelled" if !result[:ok] || result[:cancel_requested]
      end
    end
  end
end
