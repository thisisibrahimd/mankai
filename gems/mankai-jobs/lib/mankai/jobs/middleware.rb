# frozen_string_literal: true

module Mankai
  module Jobs
    # Perform middleware wraps every job run, in the order given. Each is an object with
    #
    #   def call(envelope, job)
    #     # before
    #     result = yield
    #     # after
    #     result
    #   end
    #
    # and must return the result of `yield`. Use it for concerns shared by all jobs; use a job's
    # own `before`/`after`/`around` callbacks for concerns of one job.
    #
    # Enqueue middleware (the provider's `enqueue_middleware`) is simpler: an object with
    # `call(envelope)` returning an Envelope (possibly changed) or a Failure to cancel.
    #
    # @api public
    # @since 0.1.0
    module Middleware
      # @api private
      # @since 0.1.0
      class Chain
        include Enumerable

        # @api private
        # @since 0.1.0
        def initialize(middleware = [])
          @middleware = middleware.to_a.freeze
        end

        # @api private
        # @since 0.1.0
        def each(&)
          @middleware.each(&)
        end

        # @api private
        # @since 0.1.0
        def call(envelope, job, &block)
          @middleware.reverse.reduce(block) { |inner, middleware|
            -> { middleware.call(envelope, job) { inner.call } }
          }.call
        end
      end

      # Logs the start and end of each job. With a structured, tagged logger (such as Hanami's),
      # details are passed as keywords inside a "mankai-jobs" tag; with a plain Logger, they are
      # formatted into the message.
      #
      # @api public
      # @since 0.1.0
      class Logging
        # @api public
        # @since 0.1.0
        def initialize(logger:, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
          @logger = logger
          @clock = clock
          @structured = logger.method(:info).parameters.any? { |type, _| type == :keyrest }
          @tagged = logger.respond_to?(:tagged)
        end

        # @api public
        # @since 0.1.0
        def call(envelope, _job)
          tagged do
            started = @clock.call
            details = {job: envelope.job, id: envelope.id, queue: envelope.queue, attempt: envelope.attempts + 1}
            log(:info, "start", details)
            result = yield
            log(:info, "done", details.merge(duration_ms: ((@clock.call - started) * 1000).round))
            result
          rescue StandardError => exception
            log(:error, "error", details.merge(error: exception.class.name, message: exception.message))
            raise
          end
        end

        private

        # @api private
        # @since 0.1.0
        def tagged(&)
          @tagged ? @logger.tagged("mankai-jobs", &) : yield
        end

        # @api private
        # @since 0.1.0
        def log(level, message, details)
          if @structured
            @logger.public_send(level, message, **details)
          else
            prefix = @tagged ? "" : "[mankai-jobs] "
            @logger.public_send(level, "#{prefix}#{message} #{details.map { |k, v| "#{k}=#{v}" }.join(" ")}")
          end
        end
      end

      # Captures the current locale when a job is enqueued and restores it while the job runs.
      # Works with any i18n object responding to `locale` and `with_locale(locale) { }`, such as a
      # Hanami app's "i18n" component. Use the same instance as enqueue and perform middleware
      # (the provider's `capture_locale` setting does this for you).
      #
      # @api public
      # @since 0.1.0
      class Locale
        # @api private
        # @since 0.1.0
        KEY = "locale"

        # @api public
        # @since 0.1.0
        def initialize(i18n:)
          @i18n = i18n
        end

        # Enqueue side.
        #
        # @api public
        # @since 0.1.0
        def call(envelope, job = nil, &block)
          return around(envelope, &block) if block

          envelope.with(metadata: envelope.metadata.merge(KEY => @i18n.locale.to_s))
        end

        private

        # Perform side.
        #
        # @api private
        # @since 0.1.0
        def around(envelope, &)
          locale = envelope.metadata[KEY]
          locale ? @i18n.with_locale(locale.to_sym, &) : yield
        end
      end
    end
  end
end
