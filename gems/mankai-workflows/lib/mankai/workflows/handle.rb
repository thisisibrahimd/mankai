# frozen_string_literal: true

module Mankai
  module Workflows
    # Handle for a specific workflow run returned by {Client#start}, {Client#retry}, and
    # {Client#signal_with_start}.
    #
    # @api public
    # @since 0.1.0
    class Handle
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      attr_reader :workflow_id

      # @return [String, nil]
      #
      # @api public
      # @since 0.1.0
      attr_reader :run_id

      # @return [String, nil]
      #
      # @api public
      # @since 0.1.0
      attr_reader :type

      # @param client [Client]
      # @param workflow_id [String]
      # @param run_id [String, nil]
      # @param type [String, nil]
      #
      # @api public
      # @since 0.1.0
      def initialize(client:, workflow_id:, run_id: nil, type: nil)
        @client = client
        @workflow_id = workflow_id.dup.freeze
        @run_id = run_id&.dup&.freeze
        @type = type&.dup&.freeze
        freeze
      end

      # @param name [Symbol, String]
      # @param data [Object]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def signal(name, data = nil)
        @client.signal(workflow_id, name, data)
      end

      # @param name [Symbol, String]
      # @param args [Array<Object>]
      # @param kwargs [Hash]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def query(name, *args, **kwargs)
        @client.query(workflow_id, name, *args, **kwargs)
      end

      # @param name [Symbol, String]
      # @param data [Object]
      # @param update_id [String, nil]
      # @param wait [Numeric, nil]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def update(name, data: {}, update_id: nil, wait: nil)
        @client.update(workflow_id, name, data: data, update_id: update_id, wait: wait)
      end

      # @param update_id [String]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def fetch_update(update_id)
        @client.fetch_update(update_id)
      end

      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def suspend
        @client.suspend(workflow_id)
      end

      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def resume
        @client.resume(workflow_id)
      end

      # @param reason [String, nil]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def cancel(reason: nil)
        @client.cancel(workflow_id, reason: reason)
      end

      # @param reason [String, nil]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def terminate(reason: nil)
        @client.terminate(workflow_id, reason: reason)
      end

      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def describe
        @client.describe(workflow_id)
      end

      # @param run_id [String, nil]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def history(run_id: @run_id)
        @client.history(workflow_id, run_id: run_id)
      end
    end
  end
end
