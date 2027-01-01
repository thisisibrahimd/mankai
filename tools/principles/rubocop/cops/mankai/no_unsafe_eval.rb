# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `eval` and string forms of `instance_eval`, `class_eval`, and
      # `module_eval` in gem library code to prevent code injection.
      #
      # Enforces PRINCIPLES.md #17 (Security — no dynamic eval).
      class NoUnsafeEval < Base
        MSG = "Avoid `%<method>s`; use static Ruby constructs or block DSLs instead of evaluating code " \
              "strings (PRINCIPLES.md #17)."
        RESTRICT_ON_SEND = %i[eval instance_eval class_eval module_eval].freeze

        def on_send(node)
          if node.method_name == :eval
            add_offense(node, message: format(MSG, method: :eval))
          elsif node.arguments.any? { |arg| !arg.block_pass_type? }
            add_offense(node, message: format(MSG, method: node.method_name))
          end
        end
      end
    end
  end
end
