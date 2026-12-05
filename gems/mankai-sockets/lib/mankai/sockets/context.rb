# frozen_string_literal: true

module Mankai
  module Sockets
    # Everything a backend factory may need to build a backend.
    #
    # - container:        the dry-system container, or nil outside one
    # - instrumenter:     emits mankai.sockets.* events
    # - logger:           a Logger-compatible object
    # - clock:            callable returning the current UTC Time
    # - executor_threads: how many threads run channel code, for pool-size checks
    #
    # @api public
    # @since 0.1.0
    Context = Data.define(:container, :instrumenter, :logger, :clock, :executor_threads) do
      # @api public
      # @since 0.1.0
      def initialize(clock: -> { Time.now.utc }, executor_threads: 4, **attributes)
        super
        freeze
      end
    end
  end
end
