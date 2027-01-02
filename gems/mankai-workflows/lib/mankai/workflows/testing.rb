# frozen_string_literal: true

require "mankai/workflows"
require_relative "testing/environment"
require_relative "testing/replay"
require_relative "testing/matchers"

module Mankai
  module Workflows
    # Testing helpers for durable workflows: an in-memory virtual-clock {Environment}, history
    # {.replay}, RSpec/Minitest {Matchers}, and reusable store contract suites.
    #
    # @api public
    # @since 0.1.0
    module Testing
      # Replays an exported workflow history against `workflow` and returns `Success(:replayed)`
      # or `Failure(message)` describing the first non-determinism mismatch.
      #
      # @param history [String, Hash, Array<HistoryEvent, Hash>]
      # @param workflow [Class<Workflow>, Workflow]
      # @param guard_calls [Boolean]
      # @param search_attributes [Hash{Symbol, String => Symbol}]
      # @return [Dry::Monads::Result]
      #
      # @api public
      # @since 0.1.0
      def self.replay(history, workflow, guard_calls: false, search_attributes: {})
        Replay.call(history, workflow, guard_calls: guard_calls, search_attributes: search_attributes)
      end
    end
  end
end
