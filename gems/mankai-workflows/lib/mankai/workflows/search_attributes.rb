# frozen_string_literal: true

require "dry/monads"
require "time"

module Mankai
  module Workflows
    # Validates declared workflow search attributes, coerces/normalizes values (including UTC
    # `:time` normalization and string size limits), and validates `list(where:)` filters with
    # explicit key-presence checks (`hash.key?`) so `false` and `nil` match accurately.
    #
    # @api public
    # @since 0.1.0
    module SearchAttributes
      include Dry::Monads[:result]
      extend Dry::Monads[:result]

      # Allowed search attribute types.
      #
      # @api public
      # @since 0.1.0
      TYPES = %i[string integer time boolean].freeze

      # Allowed search attribute name pattern.
      #
      # @api private
      # @since 0.1.0
      NAME_PATTERN = /\A[a-z_][a-z0-9_]*\z/

      # Maximum byte length for indexed string search attribute values.
      #
      # @api public
      # @since 0.1.0
      MAX_STRING_BYTES = 255

      # Maximum length for search attribute names.
      #
      # @api private
      # @since 0.1.0
      MAX_NAME_LENGTH = 128

      # Normalized filter predicate for one declared search attribute.
      #
      # @api private
      # @since 0.1.0
      Filter = Data.define(:name, :type, :kind, :value, :range_begin, :range_end, :exclude_end)

      module_function

      # Validates provider search attribute declarations (`{name => type}`).
      #
      # @param declarations [Hash, nil]
      # @return [Hash{String => Symbol}] frozen mapping of UTF-8 name => Symbol type
      # @raise [Mankai::Workflows::ConfigurationError]
      #
      # @api public
      # @since 0.1.0
      def validate_declarations!(declarations)
        return {}.freeze if declarations.nil?
        unless declarations.is_a?(Hash)
          raise ConfigurationError,
            "config.search_attributes must be a Hash of {name => :string|:integer|:time|:boolean}, " \
            "got #{declarations.class}"
        end

        normalized = {}
        declarations.each do |raw_name, raw_type|
          name = validate_declaration_name!(raw_name)
          type = validate_declaration_type!(raw_name, raw_type)
          if normalized.key?(name)
            raise ConfigurationError, "Duplicate search attribute declaration #{name.inspect}"
          end

          normalized[name] = type
        end
        normalized.freeze
      end

      # Validates and normalizes search attributes supplied at start or via `upsert_search_attributes`.
      #
      # @param attributes [Hash]
      # @param declarations [Hash{String => Symbol}]
      # @return [Dry::Monads::Result] Success(Hash{String => Hash}) or Failure([:undeclared|:invalid_value, detail])
      #
      # @api private
      # @since 0.1.0
      def normalize_attributes(attributes, declarations)
        return Failure[:invalid_value, "search_attributes must be a Hash"] unless attributes.is_a?(Hash)

        result = {}
        attributes.each do |raw_key, raw_value|
          key = raw_key.is_a?(Symbol) || raw_key.is_a?(String) ? raw_key.to_s : nil
          return Failure[:undeclared, raw_key] unless key && declarations.key?(key)

          type = declarations[key]
          coerced = coerce_value(key, type, raw_value)
          return coerced if coerced.failure?

          result[key] = {"type" => type.name, "value" => coerced.value!}
        end
        Success(result)
      end

      # Validates and normalizes `list(where:)` filters against declared attributes, using explicit
      # key presence (`hash.key?`) so `false` and `nil` values are never dropped.
      #
      # @param where [Hash, nil]
      # @param declarations [Hash{String => Symbol}]
      # @return [Dry::Monads::Result] Success(Array<Filter>) or Failure([:invalid_filter, detail])
      #
      # @api private
      # @since 0.1.0
      def parse_filters(where, declarations)
        return Success([]) if where.nil?
        return Failure[:invalid_filter, where] unless where.is_a?(Hash)

        filters = []
        where.each_key do |raw_key|
          parsed = parse_single_filter(raw_key, where.fetch(raw_key), declarations)
          return parsed if parsed.failure?

          filters << parsed.value!
        end
        Success(filters)
      end

      # Converts stored attribute entries back into plain Ruby values (ISO8601 strings for `:time`
      # parsed to UTC `Time`).
      #
      # @param type [Symbol, String]
      # @param value [Object]
      # @return [Object]
      #
      # @api private
      # @since 0.1.0
      def serialize_for_event(type, value)
        return nil if value.nil?

        type.to_sym == :time ? value.getutc.iso8601(6) : value
      end

      # Deserializes a value stored in history event JSON back to its typed Ruby value.
      #
      # @param type [Symbol, String]
      # @param value [Object]
      # @return [Object]
      #
      # @api private
      # @since 0.1.0
      def deserialize_from_event(type, value)
        return nil if value.nil?

        if type.to_sym == :time
          value.is_a?(Time) ? value.getutc : Time.iso8601(value.to_s).getutc
        else
          value
        end
      end

      # @api private
      # @since 0.1.0
      def parse_single_filter(raw_key, raw_val, declarations)
        key = string_or_symbol_key(raw_key)
        return Failure[:invalid_filter, raw_key] unless key && declarations.key?(key)

        build_filter(key, declarations[key], raw_val)
      end
      private_class_method :parse_single_filter

      # @api private
      # @since 0.1.0
      def string_or_symbol_key(raw_key)
        raw_key.is_a?(Symbol) || raw_key.is_a?(String) ? raw_key.to_s : nil
      end
      private_class_method :string_or_symbol_key

      # @api private
      # @since 0.1.0
      def validate_declaration_name!(raw_name)
        unless raw_name.is_a?(String) || raw_name.is_a?(Symbol)
          raise ConfigurationError,
            "Invalid search attribute name #{raw_name.inspect}; must be a String or Symbol"
        end

        str = raw_name.to_s
        unless valid_declaration_name?(str)
          raise ConfigurationError,
            "Invalid search attribute name #{raw_name.inspect}; must match #{NAME_PATTERN.inspect} " \
            "and be <= #{MAX_NAME_LENGTH} characters"
        end

        String.new(str, encoding: Encoding::UTF_8).freeze
      end
      private_class_method :validate_declaration_name!

      # @api private
      # @since 0.1.0
      def valid_declaration_name?(str)
        return false unless str.encoding.ascii_compatible? && str.valid_encoding?
        return false unless str.encoding == Encoding::UTF_8 || str.ascii_only?

        str.length <= MAX_NAME_LENGTH && NAME_PATTERN.match?(str)
      end
      private_class_method :valid_declaration_name?

      # @api private
      # @since 0.1.0
      def validate_declaration_type!(raw_name, raw_type)
        sym = if raw_type.is_a?(Symbol)
                raw_type
              else
                (raw_type.is_a?(String) ? raw_type.to_sym : nil)
              end
        return sym if sym && TYPES.include?(sym)

        raise ConfigurationError,
          "Invalid search attribute type #{raw_type.inspect} for #{raw_name.inspect}; " \
          "expected one of #{TYPES.inspect}"
      end
      private_class_method :validate_declaration_type!

      # @api private
      # @since 0.1.0
      def coerce_value(key, type, value)
        return Success(nil) if value.nil?

        case type
        when :string then coerce_string(key, value)
        when :integer then coerce_integer(key, value)
        when :boolean then coerce_boolean(key, value)
        when :time then coerce_time(key, value)
        else Failure[:invalid_value, "Unsupported type #{type.inspect} for #{key}"]
        end
      end
      private_class_method :coerce_value

      # @api private
      # @since 0.1.0
      def coerce_string(key, value)
        return Failure[:invalid_value, "#{key} must be a String, got #{value.class}"] unless value.is_a?(String)
        unless value.valid_encoding? && (value.encoding == Encoding::UTF_8 || value.ascii_only?)
          return Failure[:invalid_value, "#{key} must be valid UTF-8"]
        end
        return Failure[:invalid_value, "#{key} must not contain NUL bytes"] if value.include?("\x00")
        if value.bytesize > MAX_STRING_BYTES
          return Failure[:invalid_value, "#{key} exceeds #{MAX_STRING_BYTES} bytes"]
        end

        Success(String.new(value, encoding: Encoding::UTF_8).freeze)
      end
      private_class_method :coerce_string

      # @api private
      # @since 0.1.0
      def coerce_integer(key, value)
        return Failure[:invalid_value, "#{key} must be an Integer, got #{value.class}"] unless value.is_a?(Integer)

        Success(value)
      end
      private_class_method :coerce_integer

      # @api private
      # @since 0.1.0
      def coerce_boolean(key, value)
        unless value.equal?(true) || value.equal?(false)
          return Failure[:invalid_value, "#{key} must be true or false, got #{value.class}"]
        end

        Success(value)
      end
      private_class_method :coerce_boolean

      # @api private
      # @since 0.1.0
      def coerce_time(key, value)
        return Success(value.getutc) if value.is_a?(Time)

        if value.is_a?(String)
          begin
            return Success(Time.iso8601(value).getutc)
          rescue ArgumentError
            return Failure[:invalid_value, "#{key} must be a Time or ISO8601 String, got #{value.inspect}"]
          end
        end

        Failure[:invalid_value, "#{key} must be a Time, got #{value.class}"]
      end
      private_class_method :coerce_time

      # @api private
      # @since 0.1.0
      def build_filter(key, type, raw_val)
        return Success(build_null_filter(key, type)) if raw_val.nil?
        return build_range_filter(key, type, raw_val) if raw_val.is_a?(Range)

        val_res = coerce_value(key, type, raw_val)
        return Failure[:invalid_filter, key] if val_res.failure?

        Success(Filter.new(
          name: key, type: type, kind: :eq, value: val_res.value!,
          range_begin: nil, range_end: nil, exclude_end: false
        ))
      end
      private_class_method :build_filter

      # @api private
      # @since 0.1.0
      def build_null_filter(key, type)
        Filter.new(name: key, type: type, kind: :null, value: nil, range_begin: nil, range_end: nil, exclude_end: false)
      end
      private_class_method :build_null_filter

      # @api private
      # @since 0.1.0
      def build_range_filter(key, type, raw_val)
        return Failure[:invalid_filter, key] if type == :boolean

        b_res = coerce_range_bound(key, type, raw_val.begin)
        return Failure[:invalid_filter, key] if b_res.failure?

        e_res = coerce_range_bound(key, type, raw_val.end)
        return Failure[:invalid_filter, key] if e_res.failure?

        Success(Filter.new(
          name: key, type: type, kind: :range, value: nil,
          range_begin: b_res.value!, range_end: e_res.value!, exclude_end: raw_val.exclude_end?
        ))
      end
      private_class_method :build_range_filter

      # @api private
      # @since 0.1.0
      def coerce_range_bound(key, type, bound)
        bound.nil? ? Success(nil) : coerce_value(key, type, bound)
      end
      private_class_method :coerce_range_bound
    end
  end
end
