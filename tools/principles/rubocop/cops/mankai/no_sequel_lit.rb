# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `Sequel.lit(...)` in gem library code. Prefer Sequel's structured
      # query DSL and bound parameters to eliminate SQL injection risk.
      #
      # Enforces PRINCIPLES.md #17 (Security & parameterized SQL).
      class NoSequelLit < Base
        MSG = "Avoid `Sequel.lit`; use Sequel's structured expression DSL and bound parameters " \
              "(PRINCIPLES.md #17)."

        def_node_matcher :sequel_lit?, <<~PATTERN
          (send (const {nil? cbase} :Sequel) :lit ...)
        PATTERN

        def on_send(node)
          add_offense(node) if sequel_lit?(node)
        end
      end
    end
  end
end
