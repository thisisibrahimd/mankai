# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `Struct.new` in gem library code. Use immutable `Data.define`
      # value objects instead.
      #
      # Enforces PRINCIPLES.md #4 (Data.define for value objects).
      class NoStructNew < Base
        MSG = "Use `Data.define` instead of `Struct.new` for value objects (PRINCIPLES.md #4)."

        def_node_matcher :struct_new?, <<~PATTERN
          (send (const {nil? cbase} :Struct) :new ...)
        PATTERN

        def on_send(node)
          add_offense(node) if struct_new?(node)
        end
      end
    end
  end
end
