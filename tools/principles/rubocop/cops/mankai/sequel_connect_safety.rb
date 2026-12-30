# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Requires `Sequel.connect(...)` calls in gem library code to either use
      # block form or explicitly pass `keep_reference: false` so Sequel does not
      # leak global `Sequel::DATABASES` references.
      #
      # Enforces PRINCIPLES.md #9 (Explicit resource lifecycle).
      class SequelConnectSafety < Base
        MSG = "Pass `keep_reference: false` (or use block form) on `Sequel.connect` to avoid leaking " \
              "`Sequel::DATABASES` references (PRINCIPLES.md #9)."

        def_node_matcher :sequel_connect?, <<~PATTERN
          (send (const {nil? cbase} :Sequel) :connect ...)
        PATTERN

        def on_send(node)
          return unless sequel_connect?(node)
          return if node.parent&.block_type? && node.parent.send_node.equal?(node)
          return if keep_reference_false?(node)

          add_offense(node)
        end

        private

        def keep_reference_false?(node)
          node.arguments.any? do |arg|
            next false unless arg.hash_type?

            arg.pairs.any? do |pair|
              pair.key.sym_type? && pair.key.value == :keep_reference && pair.value.false_type?
            end
          end
        end
      end
    end
  end
end
