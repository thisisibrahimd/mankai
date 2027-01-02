# frozen_string_literal: true

module Mankai
  module Workflows
    module SQL
      # Validates `table_prefix` and resolves the seven workflow SQL table names.
      #
      # @api public
      # @since 0.1.0
      class Tables
        # Strict SQL identifier pattern for table prefixes.
        #
        # @api private
        # @since 0.1.0
        PREFIX_PATTERN = /\A[a-z_][a-z0-9_]*\z/

        # Default prefix yielding `workflow_runs`, `workflow_open_runs`, `workflow_events`,
        # `workflow_activities`, `workflow_timers`, `workflow_updates`, and `workflow_search`.
        #
        # @api public
        # @since 0.1.0
        DEFAULT_PREFIX = "workflow_"

        # Suffixes of the seven workflow tables.
        #
        # @api private
        # @since 0.1.0
        NAMES = %i[runs open_runs events activities timers updates search].freeze

        # @return [String]
        #
        # @api public
        # @since 0.1.0
        attr_reader :prefix

        # @param prefix [String, Symbol]
        # @raise [Mankai::Workflows::ConfigurationError] when `prefix` is invalid or non-UTF-8
        #
        # @api public
        # @since 0.1.0
        def initialize(prefix = DEFAULT_PREFIX)
          @prefix = self.class.validate_prefix!(prefix)
          @map = NAMES.each_with_object({}) { |name, out| out[name] = :"#{@prefix}#{name}" }.freeze
          freeze
        end

        # Validates `prefix` in valid UTF-8/ASCII against {PREFIX_PATTERN}.
        #
        # @param prefix [Object]
        # @return [String]
        # @raise [Mankai::Workflows::ConfigurationError]
        #
        # @api private
        # @since 0.1.0
        def self.validate_prefix!(prefix)
          unless prefix.is_a?(String) || prefix.is_a?(Symbol)
            raise ConfigurationError,
              "Invalid table_prefix #{prefix.inspect}; must be a String matching #{PREFIX_PATTERN.inspect}"
          end

          str = prefix.to_s
          unless str.encoding.ascii_compatible? && str.valid_encoding? &&
                 (str.encoding == Encoding::UTF_8 || str.ascii_only?) && PREFIX_PATTERN.match?(str)
            raise ConfigurationError,
              "Invalid table_prefix #{prefix.inspect}; must be valid UTF-8/ASCII matching #{PREFIX_PATTERN.inspect}"
          end

          String.new(str, encoding: Encoding::UTF_8).freeze
        end

        # @param name [Symbol]
        # @return [Symbol]
        #
        # @api public
        # @since 0.1.0
        def [](name)
          @map.fetch(name)
        end

        # @return [Hash{Symbol => Symbol}]
        #
        # @api public
        # @since 0.1.0
        def to_h
          @map.dup
        end
      end
    end
  end
end
