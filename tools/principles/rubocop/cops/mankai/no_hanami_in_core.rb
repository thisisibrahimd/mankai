# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags direct references to the `Hanami` constant in core gem library
      # files outside explicitly gated Hanami integration files.
      #
      # Enforces PRINCIPLES.md #12 (Standalone first, Hanami integration optional).
      class NoHanamiInCore < Base
        MSG = "Do not reference `Hanami` in core gem code; isolate Hanami integration in dedicated " \
              "optional files (PRINCIPLES.md #12)."

        def_node_matcher :hanami_const?, <<~PATTERN
          (const {nil? cbase} :Hanami)
        PATTERN

        def on_const(node)
          return unless hanami_const?(node)
          return if defined_check?(node)

          add_offense(node)
        end

        private

        def defined_check?(node)
          node.each_ancestor(:defined?).any?
        end
      end
    end
  end
end
