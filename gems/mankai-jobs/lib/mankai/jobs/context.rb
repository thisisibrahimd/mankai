# frozen_string_literal: true

module Mankai
  module Jobs
    # Everything a backend factory may need to build a backend.
    #
    # - container:    the dry-system container (Hanami app or slice), or nil outside one
    # - builder:      EnvelopeBuilder, for backends that create jobs themselves (recurring tasks)
    # - runner:       Runner, for backends that execute jobs
    # - recurring:    Array<Recurring::Task>
    # - clock:        callable returning the current UTC Time
    # - logger:       a Logger-compatible object
    # - instrumenter: Instrumenter, for backends that publish their own events
    #
    # @api public
    # @since 0.1.0
    Context = Data.define(:container, :builder, :runner, :recurring, :clock, :logger, :instrumenter) do
      # @api public
      # @since 0.1.0
      def initialize(instrumenter: Instrumenter::NULL, recurring: [], container: nil, **attributes)
        super
      end
    end
  end
end
