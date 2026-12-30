# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `ENV[...]` / `ENV.fetch(...)` inside provider sources and Hanami
      # providers. Read environment variables through `settings` instead.
      #
      # Enforces PRINCIPLES.md #8 (Settings for configuration, not ENV in providers).
      class NoEnvInProviders < Base
        MSG = "Read configuration from `settings` instead of `ENV` inside providers (PRINCIPLES.md #8)."

        def_node_matcher :env_const?, <<~PATTERN
          (const {nil? cbase} :ENV)
        PATTERN

        def on_const(node)
          add_offense(node) if env_const?(node)
        end
      end
    end
  end
end
