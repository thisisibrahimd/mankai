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
        MESSAGES = {
          missing_both: "Missing YARD `@api` and `@since` tags (PRINCIPLES.md #15).",
          missing_api: "Missing YARD `@api public` or `@api private` tag (PRINCIPLES.md #15).",
          missing_since: "Missing YARD `@since X.Y.Z` tag (PRINCIPLES.md #15).",
          public_in_private: "Do not tag a `private` member with `@api public`; use `@api private` " \
                             "(PRINCIPLES.md #15)."
        }.freeze

        API_TAG = /\A#\s*@api\s+(public|private)\b/
        SINCE_TAG = /\A#\s*@since\s+\d+\.\d+\.\d+\b/
        FORBIDDEN_API_BY_VISIBILITY = {private: "public"}.freeze

        # Stateless AST classification helpers for YARD visibility and declaration scanning.
        module AstHelpers
          ATTR_METHODS = %i[attr_reader attr_accessor attr_writer].freeze
          VISIBILITY_METHODS = %i[public protected private].freeze

          module_function

          def node_children(body)
            body.begin_type? ? body.children : [body]
          end

          def version_or_autoload?(child)
            (child.casgn_type? && child.name == :VERSION) ||
              (bare_send?(child) && child.method_name == :autoload)
          end

          def member_declaration?(child)
            child.def_type? || child.defs_type? || attr_declaration?(child)
          end

          def next_visibility(node, current)
            return current unless bare_send?(node)
            return current unless VISIBILITY_METHODS.include?(node.method_name) && node.arguments.empty?

            node.method_name
          end

          def attr_declaration?(node)
            bare_send?(node) && ATTR_METHODS.include?(node.method_name)
          end

          def inline_private_def?(node)
            bare_send?(node) && node.method_name == :private && node.first_argument&.def_type?
          end

          def bare_send?(node)
            node.send_type? && !node.receiver
          end

          def offense_range(node)
            loc = node.loc
            return loc.expression if node.send_type?

            loc.name || loc.expression
          end
        end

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

          check_doc_tags(node)
          rhs = node.expression
          check_scope_body(rhs.body) if rhs&.block_type?
        end

        private

        def check_type_node(node)
          check_doc_tags(node) unless namespace_wrapper?(node)
          check_scope_body(node.body)
        end

        def namespace_wrapper?(node)
          return false unless node.body
          return false if node.class_type? && node.parent_class

          wrapper_children?(AstHelpers.node_children(node.body))
        end

        def wrapper_children?(children)
          if children.any? { |child| type_declaration?(child) }
            children.none? { |child| AstHelpers.member_declaration?(child) }
          else
            children.all? { |child| AstHelpers.version_or_autoload?(child) }
          end
        end

        def type_declaration?(child)
          child.class_type? || child.module_type? || data_define_const?(child)
        end

        def check_scope_body(body)
          return unless body

          visibility = :public
          AstHelpers.node_children(body).each do |child|
            visibility = AstHelpers.next_visibility(child, visibility)
            check_member(child, visibility)
          end
        end

        def check_member(node, visibility)
          if node.def_type? || AstHelpers.attr_declaration?(node)
            check_doc_tags(node, visibility: visibility)
          elsif node.defs_type?
            check_doc_tags(node)
          elsif AstHelpers.inline_private_def?(node)
            check_doc_tags(node, visibility: :private)
          end
        end

        def check_doc_tags(node, visibility: :public)
          lines = leading_comment_lines(node.first_line)
          api_match = lines.filter_map { |text| text.match(API_TAG) }.first
          has_since = lines.any? { |text| text.match?(SINCE_TAG) }

          message = missing_tag_message(api_match, has_since, visibility)
          add_offense(AstHelpers.offense_range(node), message: message) if message
        end

        def missing_tag_message(api_match, has_since, visibility)
          return MESSAGES[:missing_both] if !api_match && !has_since
          return MESSAGES[:missing_api] unless api_match
          return MESSAGES[:missing_since] unless has_since

          MESSAGES[:public_in_private] if FORBIDDEN_API_BY_VISIBILITY[visibility] == api_match[1]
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
