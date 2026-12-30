# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags interpolated `"[mankai-...] #{...}"` strings passed to logger calls.
      # Prefer `#tagged` and structured keyword arguments (`Hanami::UniversalLogger`).
      #
      # Enforces PRINCIPLES.md #13 (Structured logging).
      class StructuredLogging < Base
        MSG = "Use structured logger kwargs (and `#tagged`) instead of flat interpolated `[mankai-*]` " \
              "log strings (PRINCIPLES.md #13)."

        RESTRICT_ON_SEND = %i[debug info warn error fatal].freeze

        def_node_matcher :logger_receiver?, <<~PATTERN
          {
            (ivar :@logger)
            (lvar :logger)
            (send _ :logger)
          }
        PATTERN

        def on_send(node)
          return unless logger_receiver?(node.receiver)
          return unless flat_prefixed_dstr?(node.first_argument)

          add_offense(node.first_argument)
        end
        alias_method :on_csend, :on_send

        private

        def flat_prefixed_dstr?(arg)
          return false unless arg&.dstr_type?

          first_part = arg.children.first
          first_part&.str_type? && first_part.value.start_with?("[mankai-")
        end
      end
    end
  end
end
