# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `xit`, `xdescribe`, `xcontext`, `xspecify`, `xexample`, and
      # `xfeature` skipped specs. Use `pending` with a reason or conditional
      # `skip` for optional backends instead of silently disabled examples.
      #
      # Enforces PRINCIPLES.md #16 (Testing discipline).
      class NoSkippedSpecs < Base
        MSG = "Do not commit `%<method>s` skipped specs; fix, remove, or use a documented `skip` " \
              "(PRINCIPLES.md #16)."
        RESTRICT_ON_SEND = %i[xit xdescribe xcontext xspecify xexample xfeature].freeze

        def on_send(node)
          return unless node.receiver.nil?

          add_offense(node, message: format(MSG, method: node.method_name))
        end
      end
    end
  end
end
