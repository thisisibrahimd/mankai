# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Requires every `rescue LoadError` in gem library code to capture the
      # exception and check `exception.path` so broken transitive requires are
      # not silently swallowed.
      #
      # Enforces PRINCIPLES.md #12 (Exact LoadError guards for optional deps).
      class ExactLoadErrorGuard < Base
        MSG = "Guard `rescue LoadError` by checking `exception.path` so transitive load errors are not " \
              "swallowed (PRINCIPLES.md #12)."

        def_node_matcher :load_error_const?, <<~PATTERN
          (const {nil? cbase} :LoadError)
        PATTERN

        def on_resbody(node)
          return unless rescues_load_error?(node)
          return if checks_exception_path?(node)

          add_offense(node)
        end

        private

        def rescues_load_error?(resbody)
          return false unless resbody.exceptions

          resbody.exceptions.any? { |exc| load_error_const?(exc) }
        end

        def checks_exception_path?(resbody)
          exc_var = resbody.exception_variable
          return false unless exc_var&.lvasgn_type? && resbody.body

          var_name = exc_var.children.first
          resbody.body.each_node(:send).any? do |send_node|
            send_node.method_name == :path &&
              send_node.receiver&.lvar_type? &&
              send_node.receiver.children.first == var_name
          end
        end
      end
    end
  end
end
