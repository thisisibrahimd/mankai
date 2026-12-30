# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags one-shot `Zlib::Inflate.inflate(...)` calls, which have no output
      # size bound and are vulnerable to decompression bombs. Stream chunks with
      # `Zlib::Inflate.new` and enforce an explicit byte cap instead.
      #
      # Enforces PRINCIPLES.md #17 (Security & bounded resource usage).
      class NoUnboundedInflate < Base
        MSG = "Avoid unbounded `Zlib::Inflate.inflate`; stream with `Zlib::Inflate.new` and enforce a " \
              "maximum output size (PRINCIPLES.md #17)."

        def_node_matcher :zlib_inflate?, <<~PATTERN
          (send (const (const {nil? cbase} :Zlib) :Inflate) :inflate ...)
        PATTERN

        def on_send(node)
          add_offense(node) if zlib_inflate?(node)
        end
      end
    end
  end
end
