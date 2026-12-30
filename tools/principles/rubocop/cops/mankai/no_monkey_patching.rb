# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Forbids refinements (`refine`, `using`) and reopening classes/modules
      # outside the `Mankai` namespace in gem library code.
      #
      # Enforces PRINCIPLES.md #14 (Zero monkey-patching).
      class NoMonkeyPatching < Base
        REFINEMENT_MSG = "Avoid `%<method>s` refinements in gem library code (PRINCIPLES.md #14)."
        OUTSIDE_NAMESPACE_MSG = "Do not define or reopen `%<name>s` outside the `Mankai` namespace " \
                                "(PRINCIPLES.md #14)."

        RESTRICT_ON_SEND = %i[refine using].freeze

        def on_send(node)
          return unless node.receiver.nil?

          add_offense(node, message: format(REFINEMENT_MSG, method: node.method_name))
        end

        def on_class(node)
          check_top_level_namespace(node)
        end

        def on_module(node)
          check_top_level_namespace(node)
        end

        private

        def check_top_level_namespace(node)
          return if nested_inside_type?(node)

          root = root_const_name(node.identifier)
          return if root == :Mankai

          add_offense(node.identifier, message: format(OUTSIDE_NAMESPACE_MSG, name: node.identifier.source))
        end

        def nested_inside_type?(node)
          node.each_ancestor(:class, :module, :sclass).any?
        end

        def root_const_name(const_node)
          current = const_node
          current = current.namespace while current.const_type? && current.namespace&.const_type?
          current.const_type? ? current.short_name : nil
        end
      end
    end
  end
end
