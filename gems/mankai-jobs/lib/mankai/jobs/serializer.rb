# frozen_string_literal: true

require "json"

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
      SCALARS = [Integer, TrueClass, FalseClass, NilClass].freeze
      # @api private
      # @since 0.1.0
      TAG = "_mankai_jobs"
      # @api private
      # @since 0.3.0
      MAX_DEPTH = 64
      # @api private
      # @since 0.3.0
      VALID_ENCODINGS = [Encoding::UTF_8, Encoding::US_ASCII].freeze
      private_constant :VALID_ENCODINGS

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
        @by_key = serializers.to_h { |serializer|
          [normalize_string(serializer.key.to_s, "serializer key"), serializer]
        }.freeze
      end

      # @return [Hash{String => Object}] a JSON-safe deep copy of the arguments
      #
      # @api private
      # @since 0.1.0
      def dump(args)
        raise SerializationError, "job arguments must be a Hash, got #{args.class}" unless args.is_a?(Hash)

        normalize(args, "args", depth: 0, seen: {}, allow_custom: true)
      end

      # A JSON-safe copy of any value (not only a Hash), e.g. a job's recorded output.
      #
      # @api private
      # @since 0.1.0
      def dump_value(value, path = "value")
        normalize(value, path, depth: 0, seen: {}, allow_custom: true)
      end

      # Validates and normalizes a hash key to a plain frozen UTF-8 String.
      #
      # @api private
      # @since 0.3.0
      def dump_key(key, path = "args")
        unless key.is_a?(String) || key.is_a?(Symbol)
          raise SerializationError, "#{path} has a #{key.class} key; only String and Symbol keys are allowed"
        end

        key_str = normalize_string(key.to_s, "#{path} key")
        raise SerializationError, "#{path} uses the reserved key #{TAG.inspect}" if key_str == TAG

        key_str
      end

      # Whether a serialized value is a tagged custom-serializer hash.
      #
      # @api private
      # @since 0.3.0
      def tagged_hash?(value)
        value.is_a?(Hash) && value.size == 2 && value.key?(TAG) && value.key?("value")
      end

      # Turns tagged values back into Ruby objects.
      #
      # @api private
      # @since 0.1.0
      def load(value)
        load_value(value, "value", depth: 0, seen: {})
      end

      private

      # @api private
      # @since 0.1.0
      def normalize(value, path, depth:, seen:, allow_custom:)
        check_depth(depth, path)

        case value
        when *SCALARS then value
        when String then normalize_string(value, path)
        when Float then normalize_float(value, path)
        when Array then normalize_array(value, path, depth: depth, seen: seen, allow_custom: allow_custom)
        when Hash then normalize_hash(value, path, depth: depth, seen: seen, allow_custom: allow_custom)
        else tagged(value, path, depth: depth, seen: seen, allow_custom: allow_custom)
        end
      end

      # @api private
      # @since 0.3.0
      def check_depth(depth, path)
        return unless depth > MAX_DEPTH

        raise SerializationError, "#{path} exceeds maximum nesting depth of #{MAX_DEPTH}"
      end

      # @api private
      # @since 0.3.0
      def track_container(value, path, seen)
        id = value.object_id
        raise SerializationError, "#{path} contains a circular reference" if seen.key?(id)

        seen[id] = true
        begin
          yield
        ensure
          seen.delete(id)
        end
      end

      # @api private
      # @since 0.3.0
      def normalize_string(value, path)
        if value.encoding == Encoding::ASCII_8BIT
          raise SerializationError, "#{path} is a binary (ASCII-8BIT) string; encode it as UTF-8 or Base64"
        end
        raise SerializationError, "#{path} is not valid #{value.encoding}" unless value.valid_encoding?

        unless VALID_ENCODINGS.include?(value.encoding)
          raise SerializationError, "#{path} has encoding #{value.encoding}, expected UTF-8"
        end

        return value if value.instance_of?(String) && value.frozen? && value.encoding == Encoding::UTF_8

        String.new(value, encoding: Encoding::UTF_8).freeze
      end

      # @api private
      # @since 0.3.0
      def normalize_float(value, path)
        raise SerializationError, "#{path} is not a finite number" unless value.finite?

        value
      end

      # @api private
      # @since 0.3.0
      def normalize_array(value, path, depth:, seen:, allow_custom:)
        track_container(value, path, seen) do
          value.each_with_index.map { |item, index|
            normalize(item, "#{path}[#{index}]", depth: depth + 1, seen: seen, allow_custom: allow_custom)
          }.freeze
        end
      end

      # @api private
      # @since 0.1.0
      def normalize_hash(value, path, depth:, seen:, allow_custom:)
        track_container(value, path, seen) do
          value.each_with_object({}) do |(key, item), result|
            key_str = dump_key(key, path)
            result[key_str] = normalize(item, "#{path}.#{key_str}", depth: depth + 1, seen: seen,
              allow_custom: allow_custom)
          end.freeze
        end
      end

      # A value of another type, dumped by the first opt-in serializer that matches it.
      #
      # @api private
      # @since 0.1.0
      def tagged(value, path, depth:, seen:, allow_custom:)
        serializer = allow_custom ? find_serializer(value, path) : nil
        return dump_with_serializer(serializer, value, path, depth: depth, seen: seen) if serializer

        raise SerializationError,
          "#{path} is a #{value.class}, which does not round-trip through JSON; " \
          "convert it explicitly (e.g. pass an id, or an ISO 8601 string), or configure a serializer for it"
      end

      # @api private
      # @since 0.3.0
      def find_serializer(value, path)
        serializers.find do |serializer|
          serializer.match?(value)
        rescue SerializationError
          raise
        rescue StandardError => exception
          raise SerializationError,
            "serializer #{serializer.key.inspect} failed to match #{path}: #{exception.message}"
        end
      end

      # @api private
      # @since 0.3.0
      def dump_with_serializer(serializer, value, path, depth:, seen:)
        key = normalize_string(serializer.key.to_s, "serializer key")
        dumped = invoke_serializer_dump(serializer, key, value, path)
        normalized = normalize(dumped, "#{path} (dumped by #{key.inspect})",
          depth: depth + 1, seen: seen, allow_custom: false)
        {TAG => key, "value" => normalized}.freeze
      end

      # @api private
      # @since 0.3.0
      def invoke_serializer_dump(serializer, key, value, path)
        serializer.dump(value)
      rescue SerializationError
        raise
      rescue StandardError => exception
        raise SerializationError, "serializer #{key.inspect} failed to dump #{path}: #{exception.message}"
      end

      # @api private
      # @since 0.3.0
      def load_value(value, path, depth:, seen:)
        check_depth(depth, path)

        case value
        when Hash then load_hash(value, path, depth: depth, seen: seen)
        when Array then load_array(value, path, depth: depth, seen: seen)
        else value
        end
      end

      # @api private
      # @since 0.3.0
      def load_hash(value, path, depth:, seen:)
        track_container(value, path, seen) do
          if value.key?(TAG)
            load_tagged(value, path, depth: depth, seen: seen)
          else
            value.each_with_object({}) do |(key, item), result|
              result[key] = load_value(item, "#{path}.#{key}", depth: depth + 1, seen: seen)
            end
          end
        end
      end

      # @api private
      # @since 0.3.0
      def load_array(value, path, depth:, seen:)
        track_container(value, path, seen) do
          value.each_with_index.map do |item, index|
            load_value(item, "#{path}[#{index}]", depth: depth + 1, seen: seen)
          end
        end
      end

      # @api private
      # @since 0.3.0
      def load_tagged(value, path, depth:, seen:)
        raise SerializationError, "#{path} is a malformed tagged value" unless tagged_hash?(value)

        key = value[TAG]
        serializer = key.is_a?(String) ? @by_key[key] : nil
        unless serializer
          raise SerializationError, "no serializer #{key.inspect} is configured to load this argument"
        end

        validate_structure(value["value"], "#{path}.value", depth: depth + 1, seen: seen)
        invoke_serializer_load(serializer, key, value["value"], path)
      end

      # @api private
      # @since 0.3.0
      def validate_structure(value, path, depth:, seen:)
        check_depth(depth, path)

        case value
        when Hash
          track_container(value, path, seen) do
            value.each { |key, item| validate_structure(item, "#{path}.#{key}", depth: depth + 1, seen: seen) }
          end
        when Array
          track_container(value, path, seen) do
            value.each_with_index do |item, index|
              validate_structure(item, "#{path}[#{index}]", depth: depth + 1, seen: seen)
            end
          end
        end
      end

      # @api private
      # @since 0.3.0
      def invoke_serializer_load(serializer, key, dumped, path)
        serializer.load(dumped)
      rescue SerializationError
        raise
      rescue StandardError => exception
        raise SerializationError, "serializer #{key.inspect} failed to load #{path}: #{exception.message}"
      end

      # @api private
      # @since 0.1.0
      DEFAULT = new([])
    end
  end
end
