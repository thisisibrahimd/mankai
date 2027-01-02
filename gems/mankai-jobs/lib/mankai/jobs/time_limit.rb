# frozen_string_literal: true

module Mankai
  module Jobs
    # How long a run may take: the job's `timeout`, counted on the monotonic clock from the start
    # of the run. Nothing interrupts a job when its time runs out. A job that declares a
    # `time_limit:` keyword on #call receives it and checks it, or passes what's left to the
    # libraries it calls; resumable steps check it at every checkpoint.
    #
    #   def call(url:, time_limit:)
    #     http.get(url, timeout: time_limit.remaining)
    #     time_limit.check!
    #   end
    #
    # @api public
    # @since 0.2.0
    class TimeLimit
      # @api private
      # @since 0.2.0
      MONOTONIC = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

      # @return [Numeric, nil] the job's timeout in seconds, nil when it has none
      #
      # @api public
      # @since 0.2.0
      attr_reader :seconds

      # @return [Float, nil] monotonic seconds at which the run expires, nil when it never does
      #
      # @api public
      # @since 0.2.0
      attr_reader :expires_at

      # @param seconds [Numeric, nil] the timeout; nil for a run that never expires
      # @param label [#to_s] names the job in the error message
      # @raise [ConfigurationError] if seconds is neither nil nor a positive number
      #
      # @api public
      # @since 0.2.0
      def initialize(seconds = nil, label: "job", clock: MONOTONIC)
        unless seconds.nil? || (Backoff.finite_non_negative?(seconds) && seconds.positive?)
          raise ConfigurationError, "#{label} timeout must be a positive number of seconds"
        end

        @seconds = seconds
        @label = label
        @clock = clock
        @expires_at = seconds && clock.call + seconds
        freeze
      end

      # @return [Float, nil] seconds left, never below 0; nil when the run never expires
      #
      # @api public
      # @since 0.2.0
      def remaining
        expires_at && [expires_at - @clock.call, 0].max
      end

      # @api public
      # @since 0.2.0
      def expired?
        !expires_at.nil? && @clock.call >= expires_at
      end

      # @raise [JobTimeoutError] once the time is up
      #
      # @api public
      # @since 0.2.0
      def check!
        raise JobTimeoutError, "#{@label} ran longer than its #{seconds}s timeout" if expired?
      end
    end
  end
end
