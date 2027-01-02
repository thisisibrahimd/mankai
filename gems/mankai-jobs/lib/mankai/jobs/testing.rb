# frozen_string_literal: true

module Mankai
  module Jobs
    # Test helpers for the memory backend, for RSpec and Minitest.
    #
    #   require "mankai/jobs/testing"
    #
    #   # RSpec
    #   RSpec.configure do |config|
    #     config.include Mankai::Jobs::Testing
    #     config.before { jobs_backend.clear }
    #   end
    #
    #   expect { post "/signup", ... }.to enqueue_job("jobs.send_welcome").with(user_id: 1).once
    #   expect(jobs_backend).to have_enqueued_job("jobs.send_welcome").on_queue("mailers")
    #   perform_enqueued_jobs { post "/signup", ... }   # runs the jobs enqueued in the block
    #
    #   # Minitest
    #   include Mankai::Jobs::Testing::Assertions
    #   assert_enqueued_jobs(1, "jobs.send_welcome") { post "/signup", ... }
    #
    # @api public
    # @since 0.1.0
    module Testing
      # Override if your provider is not named :queue, or you use a slice's backend.
      #
      # @api public
      # @since 0.1.0
      def jobs_backend
        ::Hanami.app["queue.backend"]
      end

      # @api public
      # @since 0.1.0
      def have_enqueued_job(job_key)
        HaveEnqueuedJob.new(job_key)
      end

      # @api public
      # @since 0.1.0
      def enqueue_job(job_key = nil)
        EnqueueJob.new(job_key, -> { jobs_backend })
      end

      # With a block: runs only the jobs enqueued inside it (and jobs those enqueue).
      # Without: runs every due job. Returns the outcomes.
      #
      # @api public
      # @since 0.1.0
      def perform_enqueued_jobs(now: nil)
        return jobs_backend.drain(now: now) unless block_given?

        before = jobs_backend.enqueued.map(&:id)
        yield
        jobs_backend.drain(now: now, only: jobs_backend.enqueued.map(&:id) - before)
      end

      # What an expectation looks for in an Envelope.
      #
      # @api private
      # @since 0.1.0
      class Criteria
        # @api private
        # @since 0.1.0
        attr_reader :job_key

        # @api private
        # @since 0.1.0
        def initialize(job_key, serializer: nil)
          @job_key = job_key&.to_s
          @serializer = serializer
          @raw_args = nil
          @args = nil
          @attributes = {}
        end

        # @api private
        # @since 0.1.0
        def args(args)
          tap do
            @raw_args = args
            @args = @serializer&.dump(args)
          end
        end

        # @api private
        # @since 0.3.0
        def use_serializer(serializer)
          return self unless serializer

          @serializer = serializer
          @args = @serializer.dump(@raw_args) unless @raw_args.nil?
          self
        end

        # @api private
        # @since 0.1.0
        def queue(queue)
          tap { @attributes[:queue] = queue.to_s }
        end

        # @api private
        # @since 0.1.0
        def priority(priority)
          tap { @attributes[:priority] = priority }
        end

        # A Time, or a Range of Times (e.g. (now..now + 60)).
        #
        # @api private
        # @since 0.1.0
        def at(time)
          tap { @at = time }
        end

        # @api private
        # @since 0.1.0
        def match?(envelope)
          expected_args = dumped_args
          (@job_key.nil? || envelope.job == @job_key) &&
            (expected_args.nil? || envelope.args == expected_args) &&
            (@at.nil? || at_match?(envelope.scheduled_at)) &&
            @attributes.all? { |key, value| envelope.public_send(key) == value }
        end

        # @api private
        # @since 0.1.0
        def describe
          shown_args = @args || @raw_args
          parts = [@job_key || "any job", shown_args && "with #{shown_args}",
                   @attributes.any? && @attributes.inspect, @at && "at #{@at}"]
          parts.select { |part| part }.join(" ")
        end

        private

        # @api private
        # @since 0.3.0
        def dumped_args
          return nil if @raw_args.nil?

          @args ||= (@serializer || Serializer.default).dump(@raw_args)
        end

        # @api private
        # @since 0.1.0
        def at_match?(time)
          return false unless time

          @at.is_a?(Range) ? @at.cover?(time) : (time - @at).abs < 0.001
        end
      end

      # @api public
      # @since 0.1.0
      module Chainable
        # @api public
        # @since 0.1.0
        def with(args = nil, **kwargs)
          tap { @criteria.args(args || kwargs) }
        end

        # @api public
        # @since 0.1.0
        def on_queue(queue)
          tap { @criteria.queue(queue) }
        end

        # @api public
        # @since 0.1.0
        def with_priority(priority)
          tap { @criteria.priority(priority) }
        end

        # @api public
        # @since 0.1.0
        def at(time)
          tap { @criteria.at(time) }
        end

        # @api public
        # @since 0.1.0
        def exactly(count)
          tap { @count = count }
        end

        # @api public
        # @since 0.1.0
        def once
          exactly(1)
        end

        # @api public
        # @since 0.1.0
        def twice
          exactly(2)
        end

        private

        # @api private
        # @since 0.1.0
        def count_matches?(matching)
          @count ? matching.size == @count : matching.any?
        end

        # " 2 time(s)" when a count was asked for, for failure messages.
        #
        # @api private
        # @since 0.1.0
        def times
          @count ? " #{@count} time(s)" : ""
        end

        # @api private
        # @since 0.1.0
        def listing(envelopes)
          envelopes.map do |envelope|
            "#{envelope.job} #{envelope.args} queue=#{envelope.queue} priority=#{envelope.priority} " \
              "at=#{envelope.scheduled_at.inspect}"
          end
        end
      end

      # expect(backend).to have_enqueued_job(...): looks at everything enqueued so far.
      #
      # @api public
      # @since 0.1.0
      class HaveEnqueuedJob
        include Chainable

        # @api public
        # @since 0.1.0
        def initialize(job_key)
          @criteria = Criteria.new(job_key)
        end

        # @api public
        # @since 0.1.0
        def matches?(backend)
          @criteria.use_serializer(backend.serializer) if backend.respond_to?(:serializer)
          @actual = backend.enqueued
          count_matches?(@actual.select { |envelope| @criteria.match?(envelope) })
        end

        # @api public
        # @since 0.1.0
        def failure_message
          "expected #{@criteria.describe}#{times} to be enqueued; enqueued: #{listing(@actual).inspect}"
        end

        # @api public
        # @since 0.1.0
        def failure_message_when_negated
          "expected #{@criteria.describe} not to be enqueued"
        end

        # @api public
        # @since 0.1.0
        def description
          "have enqueued #{@criteria.describe}"
        end
      end

      # expect { ... }.to enqueue_job(...): looks only at what the block enqueued.
      #
      # @api public
      # @since 0.1.0
      class EnqueueJob
        include Chainable

        # @api public
        # @since 0.1.0
        def initialize(job_key, backend)
          @criteria = Criteria.new(job_key)
          @backend = backend
        end

        # @api public
        # @since 0.1.0
        def supports_block_expectations?
          true
        end

        # @api public
        # @since 0.1.0
        def matches?(block)
          backend = @backend.call
          @criteria.use_serializer(backend.serializer) if backend.respond_to?(:serializer)
          before = backend.enqueued.map(&:id)
          block.call
          @actual = backend.enqueued.reject { |envelope| before.include?(envelope.id) }
          count_matches?(@actual.select { |envelope| @criteria.match?(envelope) })
        end

        # @api public
        # @since 0.1.0
        def failure_message
          "expected the block to enqueue #{@criteria.describe}#{times}; it enqueued: #{listing(@actual).inspect}"
        end

        # @api public
        # @since 0.1.0
        def failure_message_when_negated
          "expected the block not to enqueue #{@criteria.describe}; it enqueued: #{listing(@actual).inspect}"
        end

        # @api public
        # @since 0.1.0
        def description
          "enqueue #{@criteria.describe}"
        end
      end

      # Minitest assertions. Include in your test class; they use #jobs_backend.
      #
      # @api public
      # @since 0.1.0
      module Assertions
        include Testing

        # Asserts that a matching job is enqueued (in the block, if given).
        #
        # @api public
        # @since 0.1.0
        def assert_enqueued_job(job_key, args = nil, queue: nil, priority: nil, at: nil, count: nil, &block)
          criteria = criteria_for(job_key, args, queue, priority, at)
          enqueued = enqueued_during(&block)
          matching = enqueued.select { |envelope| criteria.match?(envelope) }
          ok = count ? matching.size == count : matching.any?
          expected = "#{criteria.describe}#{" #{count} time(s)" if count}"
          assert ok, "Expected #{expected} to be enqueued, found #{matching.size} among #{enqueued.size} job(s)"
        end

        # Asserts how many jobs (optionally of one key) are enqueued (in the block, if given).
        #
        # @api public
        # @since 0.1.0
        def assert_enqueued_jobs(count, job_key = nil, &block)
          criteria = Criteria.new(job_key)
          actual = enqueued_during(&block).count { |envelope| criteria.match?(envelope) }
          assert_equal count, actual, "Expected #{count} #{criteria.describe} to be enqueued, found #{actual}"
        end

        # @api public
        # @since 0.1.0
        def assert_no_enqueued_jobs(job_key = nil, &block)
          assert_enqueued_jobs(0, job_key, &block)
        end

        private

        # @api private
        # @since 0.1.0
        def criteria_for(job_key, args, queue, priority, at)
          backend = jobs_backend
          serializer = backend.serializer if backend.respond_to?(:serializer)
          criteria = Criteria.new(job_key, serializer: serializer)
          criteria.args(args) if args
          criteria.queue(queue) if queue
          criteria.priority(priority) if priority
          criteria.at(at) if at
          criteria
        end

        # @api private
        # @since 0.1.0
        def enqueued_during
          return jobs_backend.enqueued unless block_given?

          before = jobs_backend.enqueued.map(&:id)
          yield
          jobs_backend.enqueued.reject { |envelope| before.include?(envelope.id) }
        end
      end
    end
  end
end
