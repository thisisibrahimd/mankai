# frozen_string_literal: true

module Mankai
  module Jobs
    # Decides what happens after a job does not succeed.
    #
    # In order:
    # 1. Job#discard                       -> :discarded
    # 2. a matching discard_on rule        -> :discarded
    # 3. a matching retry_on rule          -> :retry until that rule's attempts are used, then :failed
    # 4. Job#retry_later                   -> :retry after `wait` (or the backoff), within max_attempts
    # 5. anything else                     -> :retry per max_attempts/backoff, then :failed
    #
    # Each retry_on rule counts its own attempts, kept in the envelope metadata under "retries".
    # max_attempts counts only the other runs: Envelope#attempts minus those rule counts.
    #
    # Swap it by passing any object with the same #call signature to the provider's
    # `retry_policy` setting.
    #
    # @api public
    # @since 0.1.0
    class RetryPolicy
      # @api private
      # @since 0.1.0
      COUNTERS = "retries"

      # @api public
      # @since 0.1.0
      def initialize(clock: -> { Time.now.utc }, random: Random.new)
        @clock = clock
        @random = random
      end

      # @param job [Performable]
      # @param envelope [Envelope]
      # @param error [ErrorInfo]
      # @param request [Performable::Discard, Performable::Retry, nil] what the job asked for, if anything
      # @param exception [Exception, nil] the raised error, if any
      # @param failure [Object, nil] the value of a returned Failure, if any
      # @return [Outcome]
      #
      # @api public
      # @since 0.1.0
      def call(job:, envelope:, error:, request: nil, exception: nil, failure: nil)
        return Outcome.discarded(envelope, error) if request.is_a?(Performable::Discard)

        rule = matching_rule(job.class.error_rules, exception: exception, failure: failure)
        return by_settings(job, envelope, error, request) unless rule
        return Outcome.discarded(envelope, error).with(rule: rule) if rule.kind == :discard

        by_rule(job, envelope, error, rule, exception || error)
      end

      private

      # @api private
      # @since 0.1.0
      def matching_rule(rules, exception:, failure:)
        matching = rules.select { |rule| rule.match?(exception: exception, failure: failure) }
        matching.find { |rule| rule.kind == :discard } || matching.find { |rule| rule.kind == :retry }
      end

      # @api private
      # @since 0.1.0
      def by_rule(job, envelope, error, rule, raw_error) # rubocop:disable Metrics/AbcSize
        counters = envelope.metadata.fetch(COUNTERS, {})
        attempt = counters.fetch(rule.key, 0) + 1
        metadata = envelope.metadata.merge(COUNTERS => counters.merge(rule.key => attempt))

        if rule.attempts != :unlimited && attempt >= rule.attempts
          return Outcome.failed(envelope, error, metadata: metadata).with(rule: rule)
        end

        jitter = rule.jitter.nil? ? job.class.config.jitter : rule.jitter
        wait = Backoff.delay(rule.wait, attempt, error: raw_error, jitter: jitter, random: @random)
        Outcome.retry(envelope, error, at: @clock.call + wait, metadata: metadata).with(rule: rule)
      end

      # @api private
      # @since 0.1.0
      def by_settings(job, envelope, error, request)
        settings = job.class.config
        attempt = unmatched_attempts(envelope) + 1
        return Outcome.failed(envelope, error) if attempt >= settings.max_attempts

        wait =
          if request.is_a?(Performable::Retry) && request.wait
            request.wait
          else
            Backoff.delay(settings.backoff, attempt, error: error, jitter: settings.jitter, random: @random)
          end

        Outcome.retry(envelope, error, at: @clock.call + wait)
      end

      # Runs so far that no retry_on rule matched.
      #
      # @api private
      # @since 0.2.0
      def unmatched_attempts(envelope)
        [envelope.attempts - envelope.metadata.fetch(COUNTERS, {}).values.sum, 0].max
      end
    end
  end
end
