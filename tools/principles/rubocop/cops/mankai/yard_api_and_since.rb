# frozen_string_literal: true

module RuboCop
  module Cop
    module Mankai
      # Requires YARD `@api public|private` and `@since X.Y.Z` tags on every
      # leaf class/module, `Data.define` value object, method definition, and
      # `attr_*` declaration in gem library code, and forbids `@api public`
      # inside a `private` visibility section.
      #
      # Enforces PRINCIPLES.md #15 (Complete, consistent YARD documentation).
      class YardApiAndSince < Base
        MISSING_BOTH_MSG = "Missing YARD `@api` and `@since` tags (PRINCIPLES.md #15)."
        MISSING_API_MSG = "Missing YARD `@api public` or `@api private` tag (PRINCIPLES.md #15)."
        MISSING_SINCE_MSG = "Missing YARD `@since X.Y.Z` tag (PRINCIPLES.md #15)."
        PUBLIC_IN_PRIVATE_MSG = "Do not tag a `private` member with `@api public`; use `@api private` " \
                                "(PRINCIPLES.md #15)."

        API_TAG = /\A#\s*@api\s+(public|private)\b/
        SINCE_TAG = /\A#\s*@since\s+\d+\.\d+\.\d+\b/
        ATTR_METHODS = %i[attr_reader attr_accessor attr_writer].freeze
        VISIBILITY_METHODS = %i[public protected private].freeze

        def_node_matcher :data_define_const?, <<~PATTERN
          (casgn _ _ {(send (const {nil? cbase} :Data) :define ...) (block (send (const {nil? cbase} :Data) :define ...) ...)})
        PATTERN

        def on_class(node)
          check_type_node(node)
        end

        def on_module(node)
          check_type_node(node)
        end

        def on_sclass(node)
          check_scope_body(node.body)
        end

        def on_casgn(node)
          return unless data_define_const?(node)

          check_doc_tags(node, is_private: false)
          rhs = node.expression
          check_scope_body(rhs.body) if rhs&.block_type?
        end

        private

        def check_type_node(node)
          check_doc_tags(node, is_private: false) unless namespace_wrapper?(node)
          check_scope_body(node.body)
        end

        def namespace_wrapper?(node)
          return false unless node.body && !(node.class_type? && node.parent_class)

          children = node_children(node.body)
          has_nested = children.any? { |child| type_declaration?(child) }
          children.all? { |child| wrapper_child?(child, has_nested: has_nested) }
        end

        def node_children(body)
          body.begin_type? ? body.children : [body]
        end

        def type_declaration?(child)
          child.class_type? || child.module_type? || data_define_const?(child)
        end

        def wrapper_child?(child, has_nested:)
          return true if type_declaration?(child) || version_or_autoload?(child)

          has_nested && !member_declaration?(child)
        end

        def version_or_autoload?(child)
          (child.casgn_type? && child.name == :VERSION) ||
            (child.send_type? && child.receiver.nil? && child.method_name == :autoload)
        end

        def member_declaration?(child)
          child.def_type? || child.defs_type? || attr_declaration?(child)
        end

        def check_scope_body(body)
          return unless body

          visibility = :public
          node_children(body).each do |child|
            visibility = next_visibility(child, visibility)
            check_member(child, visibility)
          end
        end

        def next_visibility(node, current)
          return current unless node.send_type? && node.receiver.nil?
          return current unless VISIBILITY_METHODS.include?(node.method_name) && node.arguments.empty?

          node.method_name
        end

        def check_member(node, visibility)
          if node.def_type? || node.defs_type?
            check_doc_tags(node, is_private: visibility == :private && node.def_type?)
          elsif attr_declaration?(node)
            check_doc_tags(node, is_private: visibility == :private)
          elsif inline_private_def?(node)
            check_doc_tags(node, is_private: true)
          end
        end

        def attr_declaration?(node)
          node.send_type? && node.receiver.nil? && ATTR_METHODS.include?(node.method_name)
        end

        def inline_private_def?(node)
          node.send_type? && node.receiver.nil? && node.method_name == :private &&
            node.first_argument&.def_type?
        end

        def check_doc_tags(node, is_private:)
          lines = leading_comment_lines(node.first_line)
          api_match = lines.filter_map { |text| text.match(API_TAG) }.first
          has_since = lines.any? { |text| text.match?(SINCE_TAG) }

          message = missing_tag_message(api_match, has_since, is_private: is_private)
          add_offense(offense_range(node), message: message) if message
        end

        def missing_tag_message(api_match, has_since, is_private:)
          return MISSING_BOTH_MSG if !api_match && !has_since
          return MISSING_API_MSG unless api_match
          return MISSING_SINCE_MSG unless has_since

          PUBLIC_IN_PRIVATE_MSG if is_private && api_match[1] == "public"
        end

        def offense_range(node)
          node.loc.respond_to?(:name) && node.loc.name ? node.loc.name : node.loc.expression
        end

        def leading_comment_lines(first_line)
          by_line = comments_by_line
          lines = []
          line = first_line - 1
          while line >= 1 && by_line.key?(line)
            lines << by_line[line].text
            line -= 1
          end
          lines
        end

        def comments_by_line
          @comments_by_line ||= processed_source.comments.each_with_object({}) do |comment, map|
            map[comment.loc.line] = comment
          end
        end
      end
    end
  end
end
