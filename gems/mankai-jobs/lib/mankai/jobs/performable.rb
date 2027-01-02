# frozen_string_literal: true

require "dry/configurable"
require "dry/monads"
require "dry/schema"

module Mankai
  module Jobs
    # Makes a class runnable as a job. Mankai::Jobs::Job includes it; include it yourself to turn
    # another kind of object into a job, such as an operation:
    #
    #   class ImportFeed < Bookshelf::Operation
    #     include Mankai::Jobs::Performable
    #     config.queue = "imports"
    #
    #     def call(feed_id:)
    #       feed = step fetch(feed_id)
    #       step store(feed)
    #     end
    #   end
    #
    # Settings (`config.*`) and declarations (`contract`, `retry_on`, `discard_on`, callbacks)
    # are inherited by subclasses, which may add to or override them.
    #
    # Job instances may be shared between threads (Hanami memoizes components outside tests), so
    # keep #call free of instance state. Per-run data arrives as arguments: your declared keywords,
    # plus `envelope:`, `steps:` and `time_limit:` if #call declares them.
    #
    # @api public
    # @since 0.1.0
    module Performable
      # Requests a discard from #call (see #discard). Job::Discard names the same class, as
      # Job::Retry and Job::Snooze do below.
      #
      # @api public
      # @since 0.1.0
      Discard = Data.define(:reason)

      # Requests a retry from #call. `wait` (seconds) overrides the backoff.
      #
      # @api public
      # @since 0.1.0
      Retry = Data.define(:reason, :wait)

      # Requests a snooze from #call: run again after `wait` seconds, without using an attempt.
      #
      # @api public
      # @since 0.1.0
      Snooze = Data.define(:wait)

      # Declared rule for retrying or discarding on matching errors.
      #
      # `errors` holds exception classes, exception class names (Strings, for classes that may not
      # be loaded), or Symbols matched against returned failures: `Failure(:timeout)` or
      # `Failure[:timeout, ...]`.
      #
      # @api private
      # @since 0.1.0
      ErrorRule = Data.define(:kind, :errors, :attempts, :wait, :jitter, :report, :key) do
        # @api private
        # @since 0.1.0
        def match?(exception: nil, failure: nil)
          errors.any? do |error|
            case error
            when Module then exception.is_a?(error)
            when String then exception && exception.class.ancestors.any? { |ancestor| ancestor.name == error }
            when Symbol then failure == error || (failure.is_a?(Array) && failure.first == error)
            end
          end
        end
      end

      # @api private
      # @since 0.1.0
      Callback = Data.define(:kind, :target) do
        # Runs a method name (passing any block on) or a block in the context of the job instance.
        #
        # @api private
        # @since 0.1.0
        def call(job, *args, &block)
          target.is_a?(Symbol) ? job.send(target, *args, &block) : job.instance_exec(*args, &target)
        end
      end

      # @api public
      # @since 0.1.0
      def self.included(base)
        base.extend(Dry::Configurable) unless base.respond_to?(:config)
        base.include(Dry::Monads[:result])
        base.extend(ClassMethods)
        define_settings(base)
      end

      # Each job's settings (`config.*`) and their defaults.
      #
      # @api private
      # @since 0.1.0
      SETTINGS = {
        # Queue for the job: a String, or a callable receiving the job's arguments.
        queue: "default",
        # Lower numbers run first within a queue. An Integer, or a callable receiving the arguments.
        priority: 0,
        # Runs for errors that no retry_on rule matches, including the first. Runs a rule retried
        # don't count. 1 = never retry.
        max_attempts: 1,
        # Delay between those retries: :polynomial, :exponential, seconds, or ->(attempt[, error]).
        backoff: :polynomial,
        # Random extra delay as a fraction of the backoff (0.15 = up to 15% more).
        jitter: 0.15,
        # Concurrency limits, e.g. {limit: 1, key: :account_id, duration: 300}.
        concurrency: nil,
        # Uniqueness, e.g. {by: :user_id, period: 3600} (see Unique).
        unique: nil,
        # Seconds a run may take before JobTimeoutError is raised inside it. nil = no limit.
        timeout: nil,
        # Keep the value of a successful run (Success(value), or a plain return value), which must
        # be JSON-safe. Backends that keep finished jobs store it.
        record_output: false,
        # Keep the job once finished (true), delete it (false), or use the backend's default (nil).
        preserve_finished: nil,
        # Run the job and mark it finished in one database transaction, so its writes and its
        # completion commit together (backends that support it; see the SQL backend).
        transactional: false
      }.freeze

      # Adds the settings a class does not have yet (an including class may define its own).
      #
      # @api public
      # @since 0.1.0
      def self.define_settings(base)
        existing = base.settings.map(&:name)
        SETTINGS.each do |name, default|
          base.setting(name, default: default) unless existing.include?(name)
        end
      end

      # @api public
      # @since 0.1.0
      module ClassMethods
        # Declares (with a block) or returns the dry-schema JSON contract for the arguments.
        #
        # @api public
        # @since 0.1.0
        def contract(&block)
          @contract = Dry::Schema.JSON(&block) if block
          return @contract if defined?(@contract)

          superclass.respond_to?(:contract) ? superclass.contract : nil
        end

        # @api public
        # @since 0.1.0
        def concurrency_rule
          Concurrency::Rule.from(config.concurrency)
        end

        # @api public
        # @since 0.1.0
        def unique_rule
          Unique::Rule.from(config.unique)
        end

        # The envelope attributes this job's settings give a run with these arguments. A new
        # setting that shapes the envelope is added here.
        #
        # @param args [Hash{Symbol => Object}] the arguments, loaded
        # @param serialized_args [Hash] the arguments, as stored
        # @param queue [String, nil] overrides the queue setting
        # @param priority [Integer, nil] overrides the priority setting
        # @yieldparam queue [String] the queue name; the block returns the name to use (the
        #   EnvelopeBuilder adds the app's queue prefix)
        # @return [Hash] {queue:, priority:, concurrency:, unique:, preserve_finished:}
        #
        # @api public
        # @since 0.1.0
        def envelope_attributes(
          job_key, args:, serialized_args:, now:, queue: nil, priority: nil, serializer: Serializer.default
        )
          raw_queue = queue.nil? ? resolve_setting(config.queue, args, :queue) : queue
          queue = validate_queue!(raw_queue)
          queue = yield(queue) if block_given?
          request = LockRequest.new(
            job_key: job_key, args: args, serialized_args: serialized_args, queue: queue, now: now,
            serializer: serializer
          )
          {
            queue: queue,
            priority: parse_priority(priority.nil? ? resolve_setting(config.priority, args, :priority) : priority),
            concurrency: concurrency_rule&.lock_for(request),
            unique: unique_rule&.lock_for(request),
            preserve_finished: config.preserve_finished
          }
        end

        # Retries when an error (or returned failure) matches, up to `attempts` runs counted for
        # this rule alone. When attempts run out the job fails.
        #
        #   retry_on Net::ReadTimeout, "Faraday::TimeoutError", attempts: 5, wait: :exponential
        #   retry_on :rate_limited, wait: ->(attempt, error) { 60 * attempt }
        #
        # @api public
        # @since 0.1.0
        def retry_on(*errors, attempts: 5, wait: :polynomial, jitter: nil, report: false)
          raise ArgumentError, "retry_on needs at least one error" if errors.empty?
          unless attempts == :unlimited || (attempts.is_a?(Integer) && attempts.positive?)
            raise ArgumentError,
              "attempts must be a positive Integer or :unlimited"
          end
          unless jitter.nil? || Backoff.finite_non_negative?(jitter)
            raise ArgumentError, "jitter must be a finite non-negative number or nil, got #{jitter.inspect}"
          end

          Backoff.validate!(wait)
          add_error_rule(:retry, errors, attempts: attempts, wait: wait, jitter: jitter, report: report)
        end

        # Finishes the job without recording a failure when an error (or failure) matches.
        #
        # @api public
        # @since 0.1.0
        def discard_on(*errors, report: false)
          raise ArgumentError, "discard_on needs at least one error" if errors.empty?

          add_error_rule(:discard, errors, attempts: nil, wait: nil, jitter: nil, report: report)
        end

        # Callbacks around #call. Each takes a method name or a block run on the job instance.
        #
        #   before { |envelope| ... }          a Failure returned here stops the job with that failure
        #   after  { |envelope, result| ... }  runs after a successful #call
        #   around { |envelope, run| run.call } must call `run` and return its result
        #
        # @api public
        # @since 0.1.0
        def before(method_name = nil, &block)
          add_callback(:before, method_name || block)
        end

        # @api public
        # @since 0.1.0
        def after(method_name = nil, &block)
          add_callback(:after, method_name || block)
        end

        # @api public
        # @since 0.1.0
        def around(method_name = nil, &block)
          add_callback(:around, method_name || block)
        end

        # Runs once a job is given up on: discarded, or failed with no attempts left.
        #
        #   after_discard { |envelope, error| ... }  error is the exception, or an ErrorInfo
        #
        # @api public
        # @since 0.1.0
        def after_discard(method_name = nil, &block)
          add_callback(:after_discard, method_name || block)
        end

        # Callbacks around enqueuing.
        #
        #   before_enqueue { |envelope| ... }  return a Failure to cancel, or an Envelope to replace it
        #   after_enqueue  { |envelope| ... }
        #
        # @api public
        # @since 0.1.0
        def before_enqueue(method_name = nil, &block)
          add_callback(:before_enqueue, method_name || block)
        end

        # @api public
        # @since 0.1.0
        def after_enqueue(method_name = nil, &block)
          add_callback(:after_enqueue, method_name || block)
        end

        # This class's rules in declaration order, then its parent's: checked in this order, so a
        # subclass can narrow a parent's broader rule.
        #
        # @api public
        # @since 0.1.0
        def error_rules
          (@error_rules || []) + inherited_list(:error_rules)
        end

        # @api public
        # @since 0.1.0
        def callbacks(kind)
          (inherited_list(:all_callbacks) + (@callbacks || [])).select { |callback| callback.kind == kind }
        end

        # @api public
        # @since 0.1.0
        def all_callbacks
          inherited_list(:all_callbacks) + (@callbacks || [])
        end

        private

        # @api private
        # @since 0.3.0
        def validate_queue!(value)
          unless value.is_a?(String) || value.is_a?(Symbol)
            raise ConfigurationError, "queue must be a String or Symbol, got #{value.inspect}"
          end

          text = value.to_s
          unless Registry.valid_key?(text) && !text.strip.empty?
            raise ConfigurationError,
              "queue must be a non-empty valid UTF-8 String without NUL bytes, got #{value.inspect}"
          end

          text
        end

        # @api private
        # @since 0.2.0
        def parse_priority(value)
          return value if value.is_a?(Integer)

          raise ConfigurationError, "priority must be an Integer, got #{value.inspect}"
        end

        # A setting given as a value, or as a callable taking the arguments.
        #
        # @api private
        # @since 0.1.0
        def resolve_setting(setting, args, name = :setting)
          return setting unless setting.respond_to?(:call)

          setting.call(args)
        rescue ConfigurationError, SerializationError
          raise
        rescue StandardError => exception
          raise ConfigurationError, "#{name} callable failed (#{exception.class}: #{exception.message})"
        end

        # @api private
        # @since 0.1.0
        def add_error_rule(kind, errors, **options)
          errors.each do |error|
            next if error.is_a?(Module) || error.is_a?(String) || error.is_a?(Symbol)

            raise ArgumentError,
              "#{kind}_on accepts exception classes, class names or failure symbols, got #{error.inspect}"
          end
          key = errors.map { |error| error.is_a?(Module) ? error.name : error.to_s }.join(",")
          (@error_rules ||= []) << ErrorRule.new(kind: kind, errors: errors, key: key, **options)
        end

        # @api private
        # @since 0.1.0
        def add_callback(kind, target)
          unless target.is_a?(Symbol) || target.is_a?(Proc)
            raise ArgumentError,
              "#{kind} needs a method name or a block"
          end

          (@callbacks ||= []) << Callback.new(kind: kind, target: target)
        end

        # @api private
        # @since 0.1.0
        def inherited_list(name)
          superclass.respond_to?(name) ? superclass.public_send(name) : []
        end
      end

      # @api public
      # @since 0.1.0
      def discard(reason = nil)
        Failure(Discard.new(reason))
      end

      # @api public
      # @since 0.1.0
      def retry_later(reason = nil, wait: nil)
        unless wait.nil? || Backoff.finite_non_negative?(wait)
          raise ArgumentError, "retry_later wait must be a finite non-negative number of seconds or nil"
        end

        Failure(Retry.new(reason, wait))
      end

      # Runs the job again after `wait` seconds without using up an attempt: for "not yet"
      # (a rate limit, a resource still being prepared) rather than "failed". Each snooze is
      # counted in the envelope metadata under "snoozes".
      #
      # @api public
      # @since 0.1.0
      def snooze(wait)
        unless Backoff.finite_non_negative?(wait)
          raise ArgumentError, "snooze needs a finite non-negative number of seconds"
        end

        Failure(Snooze.new(wait))
      end
    end
  end
end
