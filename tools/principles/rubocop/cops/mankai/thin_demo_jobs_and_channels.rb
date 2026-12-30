# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags direct repository dependencies (`Deps["repos.*"]`) inside demo app
      # jobs and channels. Jobs and channels should delegate business logic to
      # operations instead of reaching into repos directly.
      #
      # Enforces PRINCIPLES.md #6 (Thin jobs & channels, fat operations).
      class ThinDemoJobsAndChannels < Base
        MSG = "Inject an operation instead of `%<key>s` in jobs and channels (PRINCIPLES.md #6)."

        def_node_matcher :deps_lookup?, <<~PATTERN
          (send (const _ :Deps) :[] $...)
        PATTERN

        def on_send(node)
          deps_lookup?(node) do |args|
            args.each do |arg|
              check_dep_arg(arg)
            end
          end
        end

        private

        def check_dep_arg(arg)
          if arg.str_type?
            report_if_repo(arg, arg.value)
          elsif arg.hash_type?
            arg.each_value { |val| report_if_repo(val, val.value) if val.str_type? }
          end
        end

        def report_if_repo(node, key)
          return unless key.start_with?("repos.") || key.include?(".repos.")

          add_offense(node, message: format(MSG, key: key))
        end
      end
    end
  end
end
