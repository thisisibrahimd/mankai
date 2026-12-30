# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags class variables (`@@var`), `include Singleton`, and mutable
      # class-level instance variable assignments inside `def self.*` or
      # `class << self` (excluding `@gem_loader`).
      #
      # Enforces PRINCIPLES.md #2 (Dependency injection, no global mutable state).
      class NoClassState < Base
        CVAR_MSG = "Avoid class variables (`%<name>s`); pass state explicitly via dependency injection " \
                   "(PRINCIPLES.md #2)."
        SINGLETON_MSG = "Avoid `include Singleton`; instantiate and inject dependencies explicitly " \
                        "(PRINCIPLES.md #2)."
        CLASS_IVAR_MSG = "Avoid mutable class-level state (`%<name>s`); inject state into instances " \
                         "(PRINCIPLES.md #2)."

        ALLOWED_CLASS_IVARS = %i[@gem_loader].freeze

        def_node_matcher :include_singleton?, <<~PATTERN
          (send nil? :include (const {nil? cbase} :Singleton))
        PATTERN

        def on_cvar(node)
          add_offense(node, message: format(CVAR_MSG, name: node.source))
        end

        def on_cvasgn(node)
          add_offense(node, message: format(CVAR_MSG, name: node.children.first))
        end

        def on_send(node)
          add_offense(node, message: SINGLETON_MSG) if include_singleton?(node)
        end

        def on_ivasgn(node)
          name = node.children.first
          return if ALLOWED_CLASS_IVARS.include?(name)
          return unless inside_class_method?(node)

          add_offense(node, message: format(CLASS_IVAR_MSG, name: name))
        end

        private

        def inside_class_method?(node)
          node.each_ancestor.any? do |ancestor|
            break false if ancestor.def_type? && !inside_sclass?(ancestor)

            ancestor.defs_type? || (ancestor.def_type? && inside_sclass?(ancestor))
          end
        end

        def inside_sclass?(def_node)
          def_node.each_ancestor.any? do |ancestor|
            break false if ancestor.class_type? || ancestor.module_type?

            ancestor.sclass_type?
          end
        end
      end
    end
  end
end
