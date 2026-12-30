# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags deprecated/non-existent `config.code_reloading` checks. Hanami 3.1
      # exposes code reloading configuration via `config.reloading.enabled`.
      #
      # Enforces PRINCIPLES.md #10 (Hanami 3.1 reloading integration).
      class HanamiReloadingConfig < Base
        MSG = "Use `config.reloading.enabled` instead of `code_reloading` for Hanami 3.1 (PRINCIPLES.md #10)."
        RESTRICT_ON_SEND = %i[code_reloading].freeze

        def on_send(node)
          add_offense(node)
        end
        alias_method :on_csend, :on_send
      end
    end
  end
end
