# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags bare `raise "message"` and `raise RuntimeError` in gem library
      # code. Always raise a typed `<Gem>::Error` subclass (or `ArgumentError` /
      # `NotImplementedError` for invalid Ruby method arguments / abstract hooks).
      #
      # Enforces PRINCIPLES.md #5 (Typed error hierarchy).
      class NoBareRaise < Base
        MSG = "Raise a typed `<Gem>::Error` subclass instead of bare string or `RuntimeError` (PRINCIPLES.md #5)."
        RESTRICT_ON_SEND = %i[raise fail].freeze

        def_node_matcher :runtime_error_arg?, <<~PATTERN
          {
            (const {nil? cbase} :RuntimeError)
            (send (const {nil? cbase} :RuntimeError) :new ...)
          }
        PATTERN

        def on_send(node)
          return unless node.receiver.nil?
          return if node.arguments.empty?

          first = node.first_argument
          return unless first.str_type? || first.dstr_type? || runtime_error_arg?(first)

          add_offense(node)
        end
      end
    end
  end
end
