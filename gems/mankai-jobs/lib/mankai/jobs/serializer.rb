# frozen_string_literal: true

require "json"
require "date"

module Mankai
  module Jobs
    # Converts job arguments to and from JSON-safe values.
    #
    # By default only values that survive a JSON round trip unchanged are accepted: strings,
    # integers, finite floats, booleans, nil, arrays and hashes (String or Symbol keys, stored as
    # Strings). Anything else raises a SerializationError, so callers convert explicitly.
    #
    # To accept more types, opt in to serializers through the provider's `serializers` setting:
    #
    #   config.serializers = [Mankai::Jobs::Serializers::Time, Mankai::Jobs::Serializers::Date]
    #
    # A serializer is any object with `key`, `match?(value)`, `dump(value)` (returning a JSON-safe
    # value) and `load(dumped)`. Values are stored as {"_mankai_jobs" => key, "value" => dumped}.
    #
    # @api private
    # @since 0.1.0
    class Serializer
      # @api private
      # @since 0.1.0
      SCALARS = [String, Integer, TrueClass, FalseClass, NilClass].freeze
      # @api private
      # @since 0.1.0
      TAG = "_mankai_jobs"

      # @api private
      # @since 0.1.0
      def self.default
        DEFAULT
      end

      # Module-style helpers using the strict default.
      #
      # @api private
      # @since 0.1.0
      def self.dump(args)
        DEFAULT.dump(args)
      end

      # @api private
      # @since 0.1.0
      def self.encode(args)
        JSON.generate(DEFAULT.dump(args))
      end

      # @api private
      # @since 0.1.0
      def self.decode(json)
        JSON.parse(json)
      end

      # @api private
      # @since 0.1.0
      attr_reader :serializers

      # @api private
      # @since 0.1.0
      def initialize(serializers = [])
        @serializers = serializers.dup.freeze
        @by_key = serializers.to_h { |serializer| [serializer.key.to_s, serializer] }.freeze
      end

      # @return [Hash{String => Object}] a JSON-safe deep copy of the arguments
      #
      # @api private
      # @since 0.1.0
      def dump(args)
        raise SerializationError, "job arguments must be a Hash, got #{args.class}" unless args.is_a?(Hash)

        normalize(args, "args")
      end

      # A JSON-safe copy of any value (not only a Hash), e.g. a job's recorded output.
      #
      # @api private
      # @since 0.1.0
      def dump_value(value, path = "value")
        normalize(value, path)
      end

      # Turns tagged values back into Ruby objects.
      #
      # @api private
      # @since 0.1.0
      def load(value) # rubocop:disable Metrics/PerceivedComplexity
        case value
        when Hash
          if value.key?(TAG) && value.size == 2 && value.key?("value")
            serializer = @by_key.fetch(value[TAG].to_s) do
              raise SerializationError, "no serializer #{value[TAG].inspect} is configured to load this argument"
            end
            serializer.load(value["value"])
          else
            value.transform_values { |item| load(item) }
          end
        when Array then value.map { |item| load(item) }
        else value
        end
      end

      private

      # @api private
      # @since 0.1.0
      def normalize(value, path)
        case value
        when *SCALARS then value
        when Float
          raise SerializationError, "#{path} is not a finite number" unless value.finite?

          value
        when Array then value.each_with_index.map { |item, index| normalize(item, "#{path}[#{index}]") }
        when Hash then normalize_hash(value, path)
        else tagged(value, path)
        end
      end

      # @api private
      # @since 0.1.0
      def normalize_hash(value, path)
        if value.key?(TAG) || value.key?(TAG.to_sym)
          raise SerializationError, "#{path} uses the reserved key #{TAG.inspect}"
        end

        value.each_with_object({}) do |(key, item), result|
          unless key.is_a?(String) || key.is_a?(Symbol)
            raise SerializationError, "#{path} has a #{key.class} key; only String and Symbol keys are allowed"
          end

          result[key.to_s] = normalize(item, "#{path}.#{key}")
        end
      end

      # A value of another type, dumped by the first opt-in serializer that matches it.
      #
      # @api private
      # @since 0.1.0
      def tagged(value, path)
        serializer = serializers.find { |serializer| serializer.match?(value) }
        return {TAG => serializer.key.to_s, "value" => serializer.dump(value)} if serializer

        raise SerializationError,
          "#{path} is a #{value.class}, which does not round-trip through JSON; " \
          "convert it explicitly (e.g. pass an id, or an ISO 8601 string), or configure a serializer for it"
      end

      # @api private
      # @since 0.1.0
      DEFAULT = new([])
    end
  end
end
