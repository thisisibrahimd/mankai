# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Requires `.freeze` on constant Hash, Array, and Set literals in gem
      # library code so shared constants stay immutable.
      #
      # Enforces PRINCIPLES.md #3 (Immutability by default).
      class FrozenConstantCollections < Base
        MSG = "Freeze constant collection `%<name>s` with `.freeze` (PRINCIPLES.md #3)."

        def_node_matcher :mutable_set_constructor?, <<~PATTERN
          (send (const {nil? cbase} :Set) {:new :[]} ...)
        PATTERN

        def on_casgn(node)
          value = node.expression
          return unless value
          return unless mutable_collection?(value)

          add_offense(node, message: format(MSG, name: node.name))
        end

        private

        def mutable_collection?(node)
          node.array_type? || node.hash_type? || mutable_set_constructor?(node)
        end
      end
    end
  end
end
