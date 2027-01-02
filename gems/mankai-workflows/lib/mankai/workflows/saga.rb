# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    # Helper for registering compensating steps and running them in reverse order as shielded
    # workflow code when a later step fails or the workflow is cancelled.
    #
    # @api public
    # @since 0.1.0
    class Saga
      include Dry::Monads[:result]

      # @param workflow [Workflow, nil] optional workflow reference (defaults to current context)
      #
      # @api public
      # @since 0.1.0
      def initialize(workflow = nil)
        @workflow = workflow
        @compensations = []
      end

      # Registers a compensation block to execute during {#compensate}.
      #
      # @return [self]
      #
      # @api public
      # @since 0.1.0
      def add(&block)
        raise ArgumentError, "Saga#add requires a block" unless block

        @compensations << block
        self
      end

      # Alias of {#add}.
      #
      # @return [self]
      #
      # @api public
      # @since 0.1.0
      alias_method :add_compensation, :add

      # @return [Integer]
      #
      # @api public
      # @since 0.1.0
      def size
        @compensations.length
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def empty?
        @compensations.empty?
      end

      # Runs all registered compensations in reverse order inside a `shielded` block so
      # compensations still complete when the workflow is being cancelled.
      #
      # By default, a failing compensation does not stop the remaining ones and every error is
      # collected. With `parallel: true`, all compensations run concurrently as workflow futures.
      #
      # @param parallel [Boolean]
      # @return [Dry::Monads::Result] `Success(nil)` or `Failure(Array<Exception>)`
      #
      # @api public
      # @since 0.1.0
      def compensate(parallel: false)
        return Success(nil) if @compensations.empty?

        ctx = Engine::Context.current!
        blocks = @compensations.reverse
        @compensations = []

        errors = ctx.shielded do
          if parallel
            run_parallel(ctx, blocks)
          else
            run_sequential(blocks)
          end
        end

        errors.empty? ? Success(nil) : Failure(errors)
      end

      private

      # @api private
      # @since 0.1.0
      def run_sequential(blocks)
        errors = []
        blocks.each do |block|
          result = block.call
          errors << result.failure if result.is_a?(Dry::Monads::Result) && result.failure?
        rescue NonDeterminismError, IllegalCallError
          raise
        rescue StandardError => exception
          errors << exception
        end
        errors
      end

      # @api private
      # @since 0.1.0
      def run_parallel(ctx, blocks)
        futures = blocks.map do |block|
          ctx.async do
            ctx.shielded do
              result = block.call
              if result.is_a?(Dry::Monads::Result) && result.failure?
                [:error, result.failure]
              else
                [:ok, nil]
              end
            rescue NonDeterminismError, IllegalCallError
              raise
            rescue StandardError => exception
              [:error, exception]
            end
          end
        end

        outcomes = ctx.wait_all(futures)
        outcomes.filter_map { |tag, err| err if tag == :error }
      end
    end
  end
end
