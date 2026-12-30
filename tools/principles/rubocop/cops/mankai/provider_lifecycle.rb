# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Enforces explicit lifecycle hooks on `ProviderSource` classes (`prepare`,
      # `start`, `stop`) and forbids spawning background threads (`Thread.new`)
      # inside `ProviderSource#start` or backend `initialize` methods.
      #
      # Enforces PRINCIPLES.md #9 (Explicit lifecycle, no hidden threads).
      class ProviderLifecycle < Base
        MISSING_HOOK_MSG = "`ProviderSource` must define `#%<hook>s` lifecycle hook (PRINCIPLES.md #9)."
        THREAD_MSG = "Do not spawn `Thread.new` in `%<context>s`; start background loops explicitly " \
                     "(PRINCIPLES.md #9)."

        REQUIRED_HOOKS = %i[prepare start stop].freeze

        def_node_matcher :thread_new?, <<~PATTERN
          (send (const {nil? cbase} :Thread) {:new :start :fork} ...)
        PATTERN

        def on_class(node)
          return unless node.identifier.short_name == :ProviderSource

          defined_methods = direct_instance_methods(node.body)
          REQUIRED_HOOKS.each do |hook|
            next if defined_methods.include?(hook)

            add_offense(node.identifier, message: format(MISSING_HOOK_MSG, hook: hook))
          end
        end

        def on_def(node)
          context = forbidden_thread_context(node)
          return unless context && node.body

          node.body.each_node(:send) do |send_node|
            next unless thread_new?(send_node)

            add_offense(send_node, message: format(THREAD_MSG, context: context))
          end
        end

        private

        def direct_instance_methods(body)
          return Set.new unless body

          nodes = body.begin_type? ? body.children : [body]
          nodes.each_with_object(Set.new) do |child, set|
            set << child.method_name if child.def_type?
          end
        end

        def forbidden_thread_context(def_node)
          path = processed_source.file_path.to_s
          if def_node.method_name == :start && path.end_with?("provider_source.rb")
            "ProviderSource#start"
          elsif def_node.method_name == :initialize && path.include?("/backends/")
            "backend #initialize"
          end
        end
      end
    end
  end
end
