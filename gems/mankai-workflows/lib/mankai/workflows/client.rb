# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    # Public client for starting, retrying, signalling, updating, querying, suspending, resuming,
    # cancelling, terminating, completing async activities, describing, listing, and reading
    # histories of workflow runs.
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
      # @param client_interceptors [Array<#call>, nil]
      #
      # @api public
      # @since 0.1.0
      def initialize(executor:, client_interceptors: nil)
        @executor = executor
        @client_interceptors = (client_interceptors || executor.client_interceptors || []).dup.freeze
      end

      # Starts a new workflow run and returns `Success(Handle)`.
      #
      # @param type [String] registered workflow type name
      # @param id [String, nil] optional caller-chosen workflow id (max 255 chars)
      # @param id_conflict [Symbol] `:fail` (default) or `:use_existing`
      # @param id_reuse [Symbol] `:allow` (default), `:allow_if_faulted`, or `:reject`
      # @param queue [String, nil] optional queue override
      # @param execution_timeout [Numeric, nil] optional execution timeout in seconds
      # @param memo [Hash, nil] optional JSON-safe unindexed metadata stored with the run
      # @param search_attributes [Hash, nil] optional declared search attributes for listing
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
        memo: nil,
        search_attributes: nil,
        input: UNSET,
        **kwargs
      )
        resolved_input = input.equal?(UNSET) ? kwargs : input
        intercept(:start, workflow_id: id, workflow_type: type.to_s) do |ctx|
          @executor.start(
            type: type,
            workflow_id: id,
            input: resolved_input,
            id_conflict: id_conflict,
            id_reuse: id_reuse,
            queue: queue,
            execution_timeout: execution_timeout,
            memo: memo,
            search_attributes: search_attributes,
            metadata: ctx.metadata
          ).fmap { |run| build_handle(run) }
        end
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

        intercept(:retry, workflow_id: workflow_id) do |ctx|
          @executor.retry_run(
            workflow_id: workflow_id,
            input: resolved_input,
            metadata: ctx.metadata
          ).fmap { |run| build_handle(run) }
        end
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
        intercept(:signal, workflow_id: workflow_id) do |_ctx|
          @executor.signal(workflow_id: workflow_id, name: name, data: data)
        end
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
      # @param memo [Hash, nil]
      # @param search_attributes [Hash, nil]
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
        execution_timeout: nil,
        memo: nil,
        search_attributes: nil
      )
        intercept(:signal_with_start, workflow_id: id, workflow_type: type.to_s) do |ctx|
          @executor.signal_with_start(
            type: type,
            workflow_id: id,
            signal_name: signal,
            signal_data: data,
            input: input,
            queue: queue,
            execution_timeout: execution_timeout,
            memo: memo,
            search_attributes: search_attributes,
            metadata: ctx.metadata
          ).fmap { |(run, _sig_id)| build_handle(run) }
        end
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
        intercept(:query, workflow_id: workflow_id) do |_ctx|
          @executor.query(workflow_id: workflow_id, name: name, args: args, kwargs: kwargs)
        end
      end

      # Sends a validated synchronous update to an open workflow and waits up to `wait` seconds
      # (capped by `config.max_update_wait`) for its reply.
      #
      # @param workflow_id [String]
      # @param name [Symbol, String]
      # @param data [Object]
      # @param update_id [String, nil] optional caller-chosen idempotency key
      # @param wait [Numeric, nil] wait budget in seconds (defaults to `config.max_update_wait`)
      # @return [Dry::Monads::Result] Success(reply) or Failure
      #
      # @api public
      # @since 0.1.0
      def update(workflow_id, name, data: {}, update_id: nil, wait: nil)
        intercept(:update, workflow_id: workflow_id) do |_ctx|
          @executor.update(
            workflow_id: workflow_id,
            name: name,
            data: data,
            update_id: update_id,
            wait: wait
          )
        end
      end

      # Fetches the stored outcome of an accepted update by `update_id`.
      #
      # @param update_id [String]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def fetch_update(update_id)
        intercept(:fetch_update) do |_ctx|
          @executor.fetch_update(update_id: update_id)
        end
      end

      # Suspends an open workflow run so tasks exit without running code and queued activities wait.
      #
      # @param workflow_id [String]
      # @return [Dry::Monads::Result] Success(RunDescription) or Failure
      #
      # @api public
      # @since 0.1.0
      def suspend(workflow_id)
        intercept(:suspend, workflow_id: workflow_id) do |_ctx|
          @executor.suspend(workflow_id: workflow_id)
        end
      end

      # Resumes a suspended workflow run, releasing held activities and scheduling a workflow task.
      #
      # @param workflow_id [String]
      # @return [Dry::Monads::Result] Success(RunDescription) or Failure
      #
      # @api public
      # @since 0.1.0
      def resume(workflow_id)
        intercept(:resume, workflow_id: workflow_id) do |_ctx|
          @executor.resume(workflow_id: workflow_id)
        end
      end

      # Completes an async activity externally using its one-time completion token.
      #
      # @param token [String]
      # @param result [Object]
      # @return [Dry::Monads::Result] Success(nil), Failure(:invalid_token), or Failure[:invalid_result, Problem]
      #
      # @api public
      # @since 0.1.0
      def complete_activity(token, result = nil)
        intercept(:complete_activity) do |_ctx|
          @executor.complete_activity(token: token, result: result)
        end
      end

      # Fails an async activity externally using its one-time completion token.
      #
      # @param token [String]
      # @param problem [Problem, Hash, String]
      # @return [Dry::Monads::Result] Success(nil) or Failure(:invalid_token)
      #
      # @api public
      # @since 0.1.0
      def fail_activity(token, problem)
        intercept(:fail_activity) do |_ctx|
          @executor.fail_activity(token: token, problem: problem)
        end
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
        intercept(:cancel, workflow_id: workflow_id) do |_ctx|
          @executor.cancel(workflow_id: workflow_id, reason: reason)
        end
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
        intercept(:terminate, workflow_id: workflow_id) do |_ctx|
          @executor.terminate(workflow_id: workflow_id, reason: reason)
        end
      end

      # Describes the latest run for `workflow_id`.
      #
      # @param workflow_id [String]
      # @return [Dry::Monads::Result] Success(RunDescription) or Failure(:not_found)
      #
      # @api public
      # @since 0.1.0
      def describe(workflow_id)
        intercept(:describe, workflow_id: workflow_id) do |_ctx|
          @executor.describe(workflow_id: workflow_id)
        end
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
        intercept(:history, workflow_id: workflow_id, run_id: run_id) do |_ctx|
          @executor.history(workflow_id: workflow_id, run_id: run_id)
        end
      end

      # Lists workflow runs newest first with optional `type`/`status`/`where:` filters and run-id
      # cursor pagination.
      #
      # @param type [String, nil]
      # @param status [String, nil]
      # @param where [Hash, nil] declared search attribute equality/range filters
      # @param limit [Integer] page size (1..500, default 50)
      # @param after [String, nil] run-id cursor from previous {Page#next_cursor}
      # @return [Dry::Monads::Result] Success(Page) or Failure
      #
      # @api public
      # @since 0.1.0
      def list(type: nil, status: nil, where: nil, limit: 50, after: nil)
        intercept(:list, workflow_type: type&.to_s) do |_ctx|
          @executor.list(type: type, status: status, where: where, limit: limit, after: after)
        end
      end

      private

      # @api private
      # @since 0.1.0
      def intercept(operation, workflow_id: nil, run_id: nil, workflow_type: nil, &block)
        ctx = InterceptorContext.new(
          phase: :client,
          operation: operation,
          workflow_id: workflow_id.is_a?(String) ? workflow_id : nil,
          run_id: run_id.is_a?(String) ? run_id : nil,
          workflow_type: workflow_type
        )
        InterceptorContext.run_chain(@client_interceptors, ctx, &block)
      end

      # @api private
      # @since 0.1.0
      def build_handle(run)
        Handle.new(client: self, workflow_id: run.workflow_id, run_id: run.run_id, type: run.type)
      end
    end
  end
end
