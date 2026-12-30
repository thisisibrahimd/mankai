# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Flags `attr_reader` exposing an instance variable that holds a mutable
      # internal collection (unfrozen `[]`/`{}`/`Set.new`) or is mutated in-place
      # by the class. Return a `.dup` copy or synchronize access instead.
      #
      # Enforces PRINCIPLES.md #3 (Immutability and thread safety).
      class NoMutableAttrReader < Base
        MSG = "Avoid bare `attr_reader :%<name>s` for mutable internal collection `@%<name>s`; " \
              "return a defensive copy under lock or freeze it (PRINCIPLES.md #3)."

        COLLECTION_MUTATORS = %i[
          << []= add clear concat delete delete_if merge! pop push replace shift store unshift
        ].freeze

        def_node_matcher :mutable_collection_init?, <<~PATTERN
          {
            array
            hash
            (send (const {nil? cbase} {:Array :Hash :Set :Queue}) {:new :[]} ...)
          }
        PATTERN

        def on_class(node)
          check_body(node.body)
        end

        def on_module(node)
          check_body(node.body)
        end

        private

        def check_body(body)
          return unless body

          readers = direct_attr_readers(body)
          return if readers.empty?

          mutable_ivars = collect_mutable_ivars(body)
          readers.each do |send_node, arg_node, sym|
            ivar = :"@#{sym}"
            next unless mutable_ivars.include?(ivar)

            add_offense(arg_node, message: format(MSG, name: sym)) if send_node
          end
        end

        def direct_attr_readers(body)
          nodes = body.begin_type? ? body.children : [body]
          readers = []

          nodes.each do |child|
            next unless child.send_type? && child.receiver.nil? && child.method_name == :attr_reader

            child.arguments.each do |arg|
              readers << [child, arg, arg.value] if arg.sym_type?
            end
          end

          readers
        end

        def collect_mutable_ivars(body)
          mutable = Set.new

          body.each_descendant(:ivasgn) do |node|
            next if inside_nested_type?(node, body)

            mutable << node.children.first if mutable_collection_init?(node.expression)
          end

          body.each_descendant(:send) do |node|
            next if inside_nested_type?(node, body)
            next unless node.receiver&.ivar_type? && COLLECTION_MUTATORS.include?(node.method_name)

            mutable << node.receiver.children.first
          end

          mutable
        end

        def inside_nested_type?(node, root)
          node.each_ancestor do |ancestor|
            return false if ancestor.equal?(root)
            return true if ancestor.class_type? || ancestor.module_type?
          end
          false
        end
      end
    end
  end
end
