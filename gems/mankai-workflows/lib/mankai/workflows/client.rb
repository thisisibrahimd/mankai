# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    # Public client for starting, retrying, signalling, querying, cancelling, terminating,
    # describing, listing, and reading histories of workflow runs.
    #
    # Every method returns a `Dry::Monads::Result` (`Success` or `Failure`) for expected outcomes.
    #
    # @api public
    # @since 0.1.0
    class Client
      include Dry::Monads[:result]

      # Sentinel distinguishing omitted `input:` keyword from explicit `nil`.
      #
      # @api private
      # @since 0.1.0
      UNSET = Object.new.freeze

      # @param executor [Engine::Executor]
      #
      # @api public
      # @since 0.1.0
      def initialize(executor:)
        @executor = executor
      end

      # Starts a new workflow run and returns `Success(Handle)`.
      #
      # @param type [String] registered workflow type name
      # @param id [String, nil] optional caller-chosen workflow id (max 255 chars)
      # @param id_conflict [Symbol] `:fail` (default) or `:use_existing`
      # @param id_reuse [Symbol] `:allow` (default), `:allow_if_faulted`, or `:reject`
      # @param queue [String, nil] optional queue override
      # @param execution_timeout [Numeric, nil] optional execution timeout in seconds
      # @param input [Hash] explicit input hash (alternative to keyword arguments)
      # @param kwargs [Hash] workflow input keyword arguments
      # @return [Dry::Monads::Result] Success(Handle) or Failure
      #
      # @api public
      # @since 0.1.0
      def start(
        type,
        id: nil,
        id_conflict: :fail,
        id_reuse: :allow,
        queue: nil,
        execution_timeout: nil,
        input: UNSET,
        **kwargs
      )
        resolved_input = input.equal?(UNSET) ? kwargs : input
        @executor.start(
          type: type,
          workflow_id: id,
          input: resolved_input,
          id_conflict: id_conflict,
          id_reuse: id_reuse,
          queue: queue,
          execution_timeout: execution_timeout
        ).fmap { |run| build_handle(run) }
      end

      # Starts a new run for a closed workflow id, reusing the latest run's recorded input when no
      # input is given.
      #
      # @param workflow_id [String]
      # @param input [Hash] explicit replacement input (alternative to keyword arguments)
      # @param kwargs [Hash] replacement input keyword arguments
      # @return [Dry::Monads::Result] Success(Handle) or Failure
      #
      # @api public
      # @since 0.1.0
      def retry(workflow_id, input: UNSET, **kwargs)
        resolved_input =
          if !input.equal?(UNSET)
            input
          elsif kwargs.any?
            kwargs
          else
            UNSET
          end

        @executor.retry_run(workflow_id: workflow_id, input: resolved_input).fmap { |run| build_handle(run) }
      end

      # Returns a {Handle} referencing an existing workflow id (without querying storage).
      #
      # @param workflow_id [String]
      # @param run_id [String, nil]
      # @param type [String, nil]
      # @return [Handle]
      #
      # @api public
      # @since 0.1.0
      def handle(workflow_id, run_id: nil, type: nil)
        Handle.new(client: self, workflow_id: workflow_id, run_id: run_id, type: type)
      end

      # Sends a durable signal to the open run of `workflow_id`.
      #
      # @param workflow_id [String]
      # @param name [Symbol, String]
      # @param data [Object]
      # @return [Dry::Monads::Result] Success(signal_id) or Failure
      #
      # @api public
      # @since 0.1.0
      def signal(workflow_id, name, data = nil)
        @executor.signal(workflow_id: workflow_id, name: name, data: data)
      end

      # Atomically starts a workflow if no run is open and delivers a signal in one transaction.
      #
      # @param type [String]
      # @param id [String] workflow id
      # @param signal [Symbol, String] signal name
      # @param data [Object] signal payload
      # @param input [Hash] workflow input
      # @param queue [String, nil]
      # @param execution_timeout [Numeric, nil]
      # @return [Dry::Monads::Result] Success(Handle) or Failure
      #
      # @api public
      # @since 0.1.0
      def signal_with_start(
        type,
        id:,
        signal:,
        data: nil,
        input: {},
        queue: nil,
        execution_timeout: nil
      )
        @executor.signal_with_start(
          type: type,
          workflow_id: id,
          signal_name: signal,
          signal_data: data,
          input: input,
          queue: queue,
          execution_timeout: execution_timeout
        ).fmap { |(run, _sig_id)| build_handle(run) }
      end

      # Runs a read-only query against the latest run's committed history.
      #
      # @param workflow_id [String]
      # @param name [Symbol, String]
      # @param args [Array<Object>]
      # @param kwargs [Hash]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def query(workflow_id, name, *args, **kwargs)
        @executor.query(workflow_id: workflow_id, name: name, args: args, kwargs: kwargs)
      end

      # Requests graceful cancellation of the open run for `workflow_id`.
      #
      # @param workflow_id [String]
      # @param reason [String, nil]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def cancel(workflow_id, reason: nil)
        @executor.cancel(workflow_id: workflow_id, reason: reason)
      end

      # Immediately terminates the open run for `workflow_id`.
      #
      # @param workflow_id [String]
      # @param reason [String, nil]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def terminate(workflow_id, reason: nil)
        @executor.terminate(workflow_id: workflow_id, reason: reason)
      end

      # Describes the latest run for `workflow_id`.
      #
      # @param workflow_id [String]
      # @return [Dry::Monads::Result] Success(RunDescription) or Failure(:not_found)
      #
      # @api public
      # @since 0.1.0
      def describe(workflow_id)
        @executor.describe(workflow_id: workflow_id)
      end

      # Returns the ordered history events for `workflow_id` (latest run or specific `run_id`).
      #
      # @param workflow_id [String]
      # @param run_id [String, nil]
      # @return [Dry::Monads::Result] Success(Array<HistoryEvent>) or Failure(:not_found)
      #
      # @api public
      # @since 0.1.0
      def history(workflow_id, run_id: nil)
        @executor.history(workflow_id: workflow_id, run_id: run_id)
      end

      # Lists workflow runs newest first with optional `type`/`status` filters and run-id cursor.
      #
      # @param type [String, nil]
      # @param status [String, nil]
      # @param limit [Integer] page size (1..500, default 50)
      # @param after [String, nil] run-id cursor from previous {Page#next_cursor}
      # @return [Dry::Monads::Result] Success(Page) or Failure
      #
      # @api public
      # @since 0.1.0
      def list(type: nil, status: nil, limit: 50, after: nil)
        @executor.list(type: type, status: status, limit: limit, after: after)
      end

      private

      # @api private
      # @since 0.1.0
      def build_handle(run)
        Handle.new(client: self, workflow_id: run.workflow_id, run_id: run.run_id, type: run.type)
      end
    end
  end
end
