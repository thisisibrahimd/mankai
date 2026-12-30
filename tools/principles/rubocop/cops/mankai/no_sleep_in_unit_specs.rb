# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `sleep` calls in unit specs. Inject a fake/controllable clock or
      # condition variable instead of wall-clock sleeps.
      #
      # Enforces PRINCIPLES.md #16 (Fast, deterministic unit tests).
      class NoSleepInUnitSpecs < Base
        MSG = "Avoid `sleep` in unit specs; inject a fake clock or synchronization primitive " \
              "(PRINCIPLES.md #16)."
        RESTRICT_ON_SEND = %i[sleep].freeze

        def_node_matcher :kernel_sleep?, <<~PATTERN
          {
            (send nil? :sleep ...)
            (send (const {nil? cbase} :Kernel) :sleep ...)
          }
        PATTERN

        def on_send(node)
          add_offense(node) if kernel_sleep?(node)
        end
      end
    end
  end
end
