# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags wall-clock duration arithmetic (`Time.now - ...` or `... - Time.now`).
      # Use `Process.clock_gettime(Process::CLOCK_MONOTONIC)` for elapsed timings.
      #
      # Enforces PRINCIPLES.md #3 (Immutability & thread/clock safety).
      class NoWallClockDuration < Base
        MSG = "Avoid `Time.now` for duration math; use `Process.clock_gettime(Process::CLOCK_MONOTONIC)` " \
              "(PRINCIPLES.md #3)."
        RESTRICT_ON_SEND = %i[-].freeze

        def_node_matcher :time_now_call?, <<~PATTERN
          {
            (send (const {nil? cbase} :Time) :now)
            (send (send (const {nil? cbase} :Time) :now) {:utc :getutc :to_f :to_i})
          }
        PATTERN

        def_node_matcher :numeric_offset?, <<~PATTERN
          {
            int
            float
            (send nil? {:Integer :Float} ...)
          }
        PATTERN

        def on_send(node)
          return unless node.arguments.size == 1

          rhs = node.first_argument
          return if time_now_call?(node.receiver) && numeric_offset?(rhs)
          return unless time_now_call?(node.receiver) || time_now_call?(rhs)

          add_offense(node)
        end
      end
    end
  end
end
