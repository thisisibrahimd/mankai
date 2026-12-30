# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Requires every custom `*Error` class in gem library code (except each
      # gem's base `class Error < StandardError`) to inherit from `<Gem>::Error`
      # or another `*Error` subclass, never directly from `StandardError` or
      # `RuntimeError`.
      #
      # Enforces PRINCIPLES.md #5 (Typed error hierarchy).
      class ErrorInheritance < Base
        MSG = "Custom error `%<name>s` must inherit from `<Gem>::Error` (or a subclass), " \
              "not `%<parent>s` (PRINCIPLES.md #5)."

        FORBIDDEN_PARENTS = %w[StandardError RuntimeError Exception].freeze

        def_node_matcher :class_new_error?, <<~PATTERN
          (casgn _ $_name (send (const {nil? cbase} :Class) :new $const))
        PATTERN

        def on_class(node)
          name = node.identifier.short_name.to_s
          return unless custom_error_name?(name)

          parent = node.parent_class
          return unless parent.nil? || forbidden_parent?(parent)

          parent_name = parent ? parent.source : "Object"
          add_offense(node, message: format(MSG, name: name, parent: parent_name))
        end

        def on_casgn(node)
          class_new_error?(node) do |name, parent|
            name_str = name.to_s
            next unless custom_error_name?(name_str)
            next unless forbidden_parent?(parent)

            add_offense(node, message: format(MSG, name: name_str, parent: parent.source))
          end
        end

        private

        def custom_error_name?(name)
          name != "Error" && name.end_with?("Error")
        end

        def forbidden_parent?(parent_node)
          return false unless parent_node.const_type?

          FORBIDDEN_PARENTS.include?(parent_node.short_name.to_s) &&
            (parent_node.namespace.nil? || parent_node.namespace.cbase_type?)
        end
      end
    end
  end
end
