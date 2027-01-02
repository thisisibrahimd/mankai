# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags truthiness guards like `if value && !value.is_a?(Hash)` that treat
      # `false` (and `nil`) as absent instead of checking `Hash#key?` or
      # `!value.nil?`.
      #
      # Enforces PRINCIPLES.md #17 (Input validation — preserve false/null values).
      class KeyPresenceCheck < Base
        MSG = "Avoid truthiness guard `%<var>s && !%<var>s.is_a?(...)`, which silently accepts `false`; " \
              "check `Hash#key?` or `!%<var>s.nil?` instead (PRINCIPLES.md #17)."

        def_node_matcher :truthy_and_not_is_a?, <<~PATTERN
          (and (lvar $_var) (send (send (lvar $_var2) {:is_a? :kind_of?} _) :!))
        PATTERN

        def on_and(node)
          truthy_and_not_is_a?(node) do |var, other_var|
            next unless var == other_var

            add_offense(node, message: format(MSG, var: var))
          end
        end
      end
    end
  end
end
