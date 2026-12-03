# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Table names, all sharing a configurable prefix ("jobs_" by default).
      #
      # records         one row per job: what to run and its final state
      # ready           jobs that can run now (the table workers poll; kept small)
      # scheduled       jobs waiting for their time (including retries)
      # claimed         jobs a worker process is running
      # blocked         jobs waiting for a concurrency slot
      # failed          jobs that ran out of attempts, kept until retried or discarded
      # processes       live worker/dispatcher/scheduler/supervisor processes and heartbeats
      # semaphores      concurrency slots per concurrency key
      # pauses          paused queue names
      # recurring_tasks recurring tasks added at runtime (static ones come from configuration)
      # recurring_runs  one row per recurring task run, to enqueue each run only once
      #
      # @api private
      # @since 0.1.0
      class Tables
        # @api private
        # @since 0.1.0
        NAMES = %i[records ready scheduled claimed blocked failed processes semaphores pauses recurring_tasks
                   recurring_runs].freeze

        attr_reader :prefix

        # @api private
        # @since 0.1.0
        def initialize(prefix = "jobs_")
          @prefix = prefix.to_s
          @names = NAMES.to_h { |name| [name, :"#{@prefix}#{name}"] }.freeze
        end

        # @api private
        # @since 0.1.0
        def [](name)
          @names.fetch(name)
        end

        # @api private
        # @since 0.1.0
        def to_h
          @names
        end
      end
    end
  end
end
