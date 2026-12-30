# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags bare `warn(...)` and `Kernel.warn(...)` in gem library code.
      # Use an injected logger (or `Hanami::UniversalLogger`) instead.
      #
      # Enforces PRINCIPLES.md #13 (Observability via structured logging).
      class NoKernelWarn < Base
        MSG = "Use an injected logger instead of `Kernel#warn` (PRINCIPLES.md #13)."
        RESTRICT_ON_SEND = %i[warn].freeze

        def_node_matcher :kernel_warn?, <<~PATTERN
          {
            (send nil? :warn ...)
            (send (const {nil? cbase} :Kernel) :warn ...)
          }
        PATTERN

        def on_send(node)
          add_offense(node) if kernel_warn?(node)
        end
      end
    end
  end
end
