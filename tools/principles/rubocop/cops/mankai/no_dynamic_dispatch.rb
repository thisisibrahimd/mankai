# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `method_missing`, private-bypassing `send`/`__send__`, and
      # `const_get` in gem library code so execution stays explicit and traceable.
      #
      # Enforces PRINCIPLES.md #1 (Explicit over implicit).
      class NoDynamicDispatch < Base
        MSG = "Avoid dynamic dispatch (`%<method>s`); use explicit calls or constant references (PRINCIPLES.md #1)."
        RESTRICT_ON_SEND = %i[send __send__ const_get].freeze

        def on_send(node)
          add_offense(node, message: format(MSG, method: node.method_name))
        end
        alias_method :on_csend, :on_send

        def on_def(node)
          return unless node.method_name == :method_missing

          add_offense(node.loc.name, message: format(MSG, method: :method_missing))
        end
        alias_method :on_defs, :on_def
      end
    end
  end
end
