# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags direct `Hanami.app[...]` service-locator lookups in gem library
      # code outside explicitly permitted CLI/testing entrypoints.
      #
      # Enforces PRINCIPLES.md #2 (Dependency injection, no global mutable state).
      class NoDirectHanamiApp < Base
        MSG = "Avoid `Hanami.app[...]` service-locator lookups; inject dependencies via `initialize` or `Deps` " \
              "(PRINCIPLES.md #2)."

        def_node_matcher :hanami_app_lookup?, <<~PATTERN
          (send (send (const {nil? cbase} :Hanami) :app) :[] ...)
        PATTERN

        def on_send(node)
          add_offense(node) if hanami_app_lookup?(node)
        end
      end
    end
  end
end
