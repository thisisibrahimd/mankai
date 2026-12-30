# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags calling `.freeze` directly on a method parameter (mutating
      # caller-owned input). Duplicate first (`arg.dup.freeze`) instead.
      #
      # Enforces PRINCIPLES.md #4 (Never mutate caller-owned arguments).
      class NoInPlaceFreeze < Base
        MSG = "Do not freeze caller-owned parameter `%<name>s` in place; use `%<name>s.dup.freeze` " \
              "(PRINCIPLES.md #4)."

        def on_def(node)
          param_names = parameter_names(node.arguments)
          return if param_names.empty?

          check_body(node.body, param_names)
        end
        alias_method :on_defs, :on_def

        private

        def parameter_names(args_node)
          return Set.new unless args_node

          names = Set.new
          args_node.each_descendant do |arg|
            next unless %i[arg optarg restarg kwarg kwoptarg kwrestarg].include?(arg.type)
            next unless arg.children.first

            names << arg.children.first
          end
          names
        end

        def check_body(body, param_names)
          return unless body

          reassigned = reassigned_vars(body)
          body.each_node(:send) do |send_node|
            next unless send_node.method_name == :freeze && send_node.arguments.empty?
            next unless send_node.receiver&.lvar_type?

            name = send_node.receiver.children.first
            next unless param_names.include?(name) && !reassigned.include?(name)

            add_offense(send_node, message: format(MSG, name: name))
          end
        end

        def reassigned_vars(body)
          names = Set.new
          body.each_node(:lvasgn) { |asgn| names << asgn.children.first }
          names
        end
      end
    end
  end
end
