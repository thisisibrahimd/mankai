# frozen_string_literal: true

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

      # @api public
      # @since 0.1.0
      Step = Struct.new(:name, :cursor, :steps) do
        # Records progress, then pauses the job if its worker is stopping.
        #
        # @api public
        # @since 0.1.0
        def advance!(value)
          self.cursor = value
          steps.record(name, value)
          checkpoint!
        end

        # Records progress without checking for interruption.
        #
        # @api public
        # @since 0.1.0
        def set!(value)
          self.cursor = value
          steps.record(name, value)
        end

        # @api public
        # @since 0.1.0
        def checkpoint!
          steps.checkpoint!
        end
      end

      # @api public
      # @since 0.1.0
      def initialize(progress = nil, interrupted: -> { false })
        progress ||= {}
        @completed = Array(progress["completed"]).dup
        @current = progress["current"]
        @cursor = progress["cursor"]
        @interrupted = interrupted
      end

      # Runs the block unless the step already completed. The block receives a Step whose
      # `cursor` is where a previous run stopped (or `start:` the first time).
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

      # @api public
      # @since 0.1.0
      def checkpoint!
        throw INTERRUPT, INTERRUPT if @interrupted.call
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
