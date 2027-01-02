# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Workflows
    # Explicit allow-list registry for workflows and namespace-scoped resolver for activities.
    #
    # Never turns stored type names into Ruby constants, and resolves workflow and activity
    # components fresh from the container on every task so `Hanami.app.reload` takes effect on the
    # next task.
    #
    # @api public
    # @since 0.1.0
    class Registry
      include Dry::Monads[:result]

      # Default container key prefix under which activities must live.
      #
      # @api public
      # @since 0.1.0
      DEFAULT_ACTIVITIES_NAMESPACE = "activities"

      # @return [String]
      #
      # @api public
      # @since 0.1.0
      attr_reader :activities_namespace

      # @return [String, nil]
      #
      # @api public
      # @since 0.1.0
      attr_reader :slice_prefix

      # @param workflows [Hash{String => String}] map of workflow type name to container key
      # @param container [#key?, #[]] container resolving workflow and activity keys
      # @param activities_namespace [String] required key namespace prefix for activities
      # @param slice_prefix [String, nil] optional slice prefix (e.g. `"billing"`)
      # @param slice_resolver [#call, nil] optional resolver `->(slice_name)` for cross-slice lookups
      # @param validate_keys [Boolean] verify configured keys exist in `container` without resolving
      # @raise [Mankai::Workflows::ConfigurationError] when configuration shape or keys are invalid
      #
      # @api public
      # @since 0.1.0
      def initialize(
        workflows:,
        container:,
        activities_namespace: DEFAULT_ACTIVITIES_NAMESPACE,
        slice_prefix: nil,
        slice_resolver: nil,
        validate_keys: true
      )
        @container = container
        @activities_namespace = validate_namespace!(activities_namespace)
        @slice_prefix = validate_slice_prefix!(slice_prefix)
        @slice_resolver = slice_resolver
        @workflows = build_workflows_map!(workflows, validate_keys: validate_keys)
        freeze
      end

      # Returns a frozen copy of the registered `type => container_key` map.
      #
      # @return [Hash{String => String}]
      #
      # @api public
      # @since 0.1.0
      def workflows
        @workflows.dup.freeze
      end

      # @param type [Object]
      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def registered?(type)
        type.is_a?(String) && @workflows.key?(type)
      end

      # Returns the container key for a registered workflow type, or `nil`.
      #
      # @param type [Object]
      # @return [String, nil]
      #
      # @api public
      # @since 0.1.0
      def workflow_key(type)
        return nil unless type.is_a?(String)

        @workflows[type]
      end

      # Resolves a workflow component fresh from the container and verifies it subclasses {Workflow}.
      #
      # @param type [String]
      # @return [Dry::Monads::Result] Success(Workflow) or Failure(:unknown_workflow)
      # @raise [Mankai::Workflows::ConfigurationError] when the mapped component is not a {Workflow}
      #
      # @api public
      # @since 0.1.0
      def resolve_workflow(type)
        key = workflow_key(type)
        return Failure(:unknown_workflow) unless key

        target_container, local_key = container_for_key(key)
        unless target_container && key_registered?(target_container, local_key)
          raise ConfigurationError,
            "Workflow type #{type.inspect} maps to unregistered container key #{key.inspect}"
        end

        instance = target_container[local_key]
        unless instance.is_a?(Workflow)
          raise ConfigurationError,
            "Workflow type #{type.inspect} maps to #{key.inspect}, which resolved to " \
            "#{instance.class} instead of a Mankai::Workflows::Workflow subclass"
        end

        Success(instance)
      end

      # Resolves an activity component fresh from the container, enforcing the activities namespace
      # and verifying it subclasses {Activity}.
      #
      # @param key [Object]
      # @return [Dry::Monads::Result] Success(Activity) or Failure(Problem)
      #
      # @api public
      # @since 0.1.0
      def resolve_activity(key)
        unless valid_non_empty_string?(key)
          return Failure(
            Problem.configuration(detail: "Activity key must be a non-empty UTF-8 String, got #{key.inspect}")
          )
        end

        qualified = qualify_activity_key(key)
        target_container, local_key = container_for_key(qualified)

        unless activity_in_namespace?(local_key)
          return Failure(
            Problem.configuration(
              detail: "Activity key #{key.inspect} is outside the allowed `#{@activities_namespace}.` namespace"
            )
          )
        end

        unless target_container && key_registered?(target_container, local_key)
          return Failure(
            Problem.configuration(
              detail: "Activity key #{key.inspect} is not registered in the container"
            )
          )
        end

        instance = target_container[local_key]
        unless instance.is_a?(Activity)
          return Failure(
            Problem.configuration(
              detail: "Activity key #{key.inspect} resolved to #{instance.class}, " \
                      "which does not subclass Mankai::Workflows::Activity"
            )
          )
        end

        Success(instance)
      end

      # Qualifies an activity key with the registry's slice prefix when configured and the key is
      # not already slice-qualified.
      #
      # @param key [String]
      # @return [String]
      #
      # @api private
      # @since 0.1.0
      def qualify_activity_key(key)
        return key if @slice_prefix.nil? || key.include?(":")

        "#{@slice_prefix}:#{key}"
      end

      # Qualifies a workflow type with the registry's slice prefix when configured and not already
      # slice-qualified.
      #
      # @param type [String]
      # @return [String]
      #
      # @api private
      # @since 0.1.0
      def qualify_workflow_type(type)
        return type if @slice_prefix.nil? || type.include?(":")

        "#{@slice_prefix}:#{type}"
      end

      private

      # @api private
      # @since 0.1.0
      def build_workflows_map!(workflows, validate_keys:)
        unless workflows.is_a?(Hash)
          raise ConfigurationError,
            "config.workflows must be a Hash mapping type names to container keys, got #{workflows.class}"
        end

        workflows.each_with_object({}) { |(type, key), out|
          normalized_type, normalized_key = normalize_workflow_entry!(type, key)
          qualified_type = qualify_workflow_type(normalized_type)
          if out.key?(qualified_type)
            raise ConfigurationError,
              "Duplicate workflow type #{qualified_type.inspect} in config.workflows"
          end

          verify_workflow_key!(qualified_type, normalized_key) if validate_keys
          out[qualified_type] = normalized_key
        }.freeze
      end

      # @api private
      # @since 0.1.0
      def normalize_workflow_entry!(type, key)
        unless valid_non_empty_string?(type)
          raise ConfigurationError,
            "Workflow type name #{type.inspect} (for key #{key.inspect}) " \
            "must be a non-empty valid UTF-8 String without NUL bytes"
        end
        unless valid_non_empty_string?(key)
          raise ConfigurationError,
            "Workflow container key #{key.inspect} (for type #{type.inspect}) " \
            "must be a non-empty valid UTF-8 String without NUL bytes"
        end

        [
          String.new(type, encoding: Encoding::UTF_8).freeze,
          String.new(key, encoding: Encoding::UTF_8).freeze
        ]
      end

      # @api private
      # @since 0.1.0
      def verify_workflow_key!(type, key)
        target_container, local_key = container_for_key(key)
        return if target_container && key_registered?(target_container, local_key)

        raise ConfigurationError,
          "Workflow type #{type.inspect} maps to container key #{key.inspect}, " \
          "which is not registered in the container"
      end

      # @api private
      # @since 0.1.0
      def validate_namespace!(namespace)
        unless valid_non_empty_string?(namespace)
          raise ConfigurationError,
            "activities_namespace must be a non-empty valid UTF-8 String, got #{namespace.inspect}"
        end

        String.new(namespace.delete_suffix("."), encoding: Encoding::UTF_8).freeze
      end

      # @api private
      # @since 0.1.0
      def validate_slice_prefix!(prefix)
        return nil if prefix.nil?
        unless valid_non_empty_string?(prefix)
          raise ConfigurationError,
            "slice_prefix must be a non-empty valid UTF-8 String or nil, got #{prefix.inspect}"
        end

        String.new(prefix, encoding: Encoding::UTF_8).freeze
      end

      # @api private
      # @since 0.1.0
      def valid_non_empty_string?(value)
        value.is_a?(String) && !value.empty? && Values.utf8_compatible?(value) && !value.include?("\x00")
      end

      # @api private
      # @since 0.1.0
      def activity_in_namespace?(local_key)
        local_key.start_with?("#{@activities_namespace}.")
      end

      # @api private
      # @since 0.1.0
      def container_for_key(key)
        return [@container, key] unless key.include?(":")

        slice_name, local_key = key.split(":", 2)
        return [@container, local_key] if @slice_prefix == slice_name
        return [@slice_resolver.call(slice_name), local_key] if @slice_resolver

        [@container, key]
      end

      # @api private
      # @since 0.1.0
      def key_registered?(container, key)
        if container.respond_to?(:key?)
          container.key?(key)
        elsif container.respond_to?(:keys)
          Array(container.keys).include?(key)
        else
          false
        end
      end
    end
  end
end
