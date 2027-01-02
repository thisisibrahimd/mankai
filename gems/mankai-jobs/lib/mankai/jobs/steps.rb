# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Jobs
    # Resumable jobs. Declare a `steps:` keyword on #call to receive a Steps object:
    #
    #   def call(import_id:, steps:)
    #     steps.step(:download) { download(import_id) }
    #
    #     steps.step(:process) do |step|
    #       rows(import_id, after: step.cursor).each do |row|
    #         process(row)
    #         step.advance!(row.id)   # saves the cursor, then pauses here if the worker is stopping
    #                                 # (or raises JobTimeoutError once the job's timeout has passed)
    #       end
    #     end
    #
    #     steps.step(:finish) { notify(import_id) }
    #   end
    #
    # Completed steps are skipped when the job runs again, and an unfinished step starts from its
    # last cursor. Progress is kept when the job is retried after an error, and when a stopping
    # worker interrupts it at a checkpoint (which re-enqueues it without using up an attempt).
    #
    # Checkpoints also enforce the job's `timeout`: past it, a checkpoint raises JobTimeoutError,
    # which retry rules handle like any error, and the retry resumes from the saved cursor. A
    # stopping worker takes precedence, so a job out of time during a deploy pauses instead.
    #
    # Code between checkpoints may run again after an interruption or a crash, so keep each unit
    # of work idempotent.
    #
    # @api public
    # @since 0.1.0
    class Steps
      # @api private
      # @since 0.1.0
      METADATA_KEY = "steps"

      # Thrown to unwind out of a job at a checkpoint; caught by the Runner.
      #
      # @api private
      # @since 0.1.0
      INTERRUPT = :mankai_jobs_interrupt

      # Active cursor handle passed to a resumable step block.
      #
      # @api public
      # @since 0.1.0
      class Step
        # @api public
        # @since 0.1.0
        attr_reader :name, :cursor

        # @api private
        # @since 0.1.0
        attr_reader :steps

        # @api private
        # @since 0.1.0
        def initialize(name, cursor, steps)
          @name = name
          @cursor = cursor
          @steps = steps
        end

        # Records progress, then checks in: pauses the job if its worker is stopping, and raises
        # JobTimeoutError if its time is up.
        #
        # @api public
        # @since 0.1.0
        def advance!(value)
          set!(value)
          checkpoint!
        end

        # Records progress without checking for interruption.
        #
        # @api public
        # @since 0.1.0
        def set!(value)
          @cursor = value
          steps.record(name, value)
        end

        # Records progress without checking for interruption (alias for {#set!}).
        #
        # @api public
        # @since 0.1.0
        def cursor=(value)
          set!(value)
        end

        # @api public
        # @since 0.1.0
        def checkpoint!
          steps.checkpoint!
        end
      end

      # @param interrupted [#call] returns true when the worker is stopping
      # @param time_limit [TimeLimit] the run's time limit, checked at every checkpoint
      #
      # @api public
      # @since 0.1.0
      def initialize(progress = nil, interrupted: -> { false }, time_limit: TimeLimit.new)
        progress ||= {}
        @completed = Array(progress["completed"]).dup
        @current = progress["current"]
        @cursor = progress["cursor"]
        @interrupted = interrupted
        @time_limit = time_limit
      end

      # Runs the block unless the step already completed. The block receives a Step whose
      # `cursor` is where a previous run stopped (or `start:` the first time).
      #
      # When the block returns a `Dry::Monads::Result::Failure` (including `snooze`,
      # `retry_later`, or `discard`), the step is not marked completed and its saved cursor is
      # preserved so the next run can resume it.
      #
      # @api public
      # @since 0.1.0
      def step(name, start: nil)
        name = name.to_s
        return if completed?(name)

        checkpoint!
        cursor = @current == name ? @cursor : start
        record(name, cursor)
        result = yield Step.new(name, cursor, self)
        return result if result.is_a?(Dry::Monads::Result::Failure)

        @completed << name
        @current = nil
        @cursor = nil
        result
      end

      # @api public
      # @since 0.1.0
      def completed?(name)
        @completed.include?(name.to_s)
      end

      # @api public
      # @since 0.1.0
      def record(name, cursor)
        @current = name
        @cursor = cursor
      end

      # Pauses the job if its worker is stopping, else raises JobTimeoutError if its time is up.
      #
      # @api public
      # @since 0.1.0
      def checkpoint!
        throw INTERRUPT, INTERRUPT if @interrupted.call

        @time_limit.check!
      end

      # @api public
      # @since 0.1.0
      def progress
        {"completed" => @completed.dup, "current" => @current, "cursor" => @cursor}
      end

      # @api public
      # @since 0.1.0
      def started?
        @completed.any? || !@current.nil?
      end
    end
  end
end
