# frozen_string_literal: true

require "dry/monads"
require "json"

module Mankai
  module Workflows
    # Validates and normalizes JSON-safe values crossing workflow, activity, signal, and query
    # boundaries.
    #
    # Rejects circular references, nesting deeper than {MAX_DEPTH}, invalid UTF-8 or
    # non-ASCII-compatible string encodings, non-finite floats (`NaN`, `Infinity`), and
    # non-JSON Ruby objects (such as `Time`, `Date`, `Object`), while permitting acyclic shared
    # DAG references.
    #
    # @api private
    # @since 0.1.0
    module Values
      extend Dry::Monads[:result]

      # Maximum allowed container nesting depth.
      #
      # @api public
      # @since 0.1.0
      MAX_DEPTH = 64

      # Maximum allowed serialized JSON byte size for bounded payloads (memo, heartbeat details,
      # custom notifications, update replies).
      #
      # @api public
      # @since 0.1.0
      MAX_PAYLOAD_BYTES = 65_536

      class << self
        # Validates a value for JSON safety and returns its JSON-round-tripped representation
        # (with string Hash keys and plain JSON primitives).
        #
        # @param value [Object]
        # @param label [String] argument/field name included in validation errors
        # @param max_bytes [Integer, nil] optional maximum serialized UTF-8 JSON byte length
        # @return [Dry::Monads::Result] Success(normalized_value) or Failure(Problem)
        #
        # @api private
        # @since 0.1.0
        def validate_and_normalize(value, label: "value", max_bytes: nil)
          error = check(value, depth: 0, ancestors: {}.compare_by_identity, path: label)
          return Failure(Problem.validation(detail: error)) if error

          json = JSON.generate(value)
          if max_bytes && json.bytesize > max_bytes
            return Failure(
              Problem.validation(
                detail: "#{label} exceeds maximum size of #{max_bytes} bytes (got #{json.bytesize} bytes)"
              )
            )
          end

          Success(JSON.parse(json))
        rescue JSON::GeneratorError, JSON::ParserError, Encoding::UndefinedConversionError => exception
          Failure(Problem.validation(detail: "#{label}: #{exception.message}"))
        end

        # Validates a value without round-tripping.
        #
        # @param value [Object]
        # @param label [String]
        # @return [Dry::Monads::Result] Success(value) or Failure(Problem)
        #
        # @api private
        # @since 0.1.0
        def validate(value, label: "value")
          error = check(value, depth: 0, ancestors: {}.compare_by_identity, path: label)
          return Failure(Problem.validation(detail: error)) if error

          Success(value)
        end

        # Encodes a validated JSON-safe value to a JSON string.
        #
        # @param value [Object]
        # @return [String]
        #
        # @api private
        # @since 0.1.0
        def dump(value)
          JSON.generate(value)
        end

        # Encodes a validated JSON-safe value to a canonical JSON string with sorted Hash keys so
        # semantically identical Hashes produce identical digests regardless of insertion order.
        #
        # @param value [Object]
        # @return [String]
        #
        # @api private
        # @since 0.1.0
        def canonical_dump(value)
          JSON.generate(canonicalize(value))
        end

        # @api private
        # @since 0.1.0
        def canonicalize(value)
          case value
          when Hash
            value.keys.map(&:to_s).sort.each_with_object({}) do |key, out|
              raw = value.key?(key) ? value[key] : value[key.to_sym]
              out[key] = canonicalize(raw)
            end
          when Array
            value.map { |item| canonicalize(item) }
          else
            value
          end
        end
        private :canonicalize

        # Parses a JSON string back into Ruby primitives.
        #
        # @param str [String, nil]
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def load(str)
          return nil if str.nil?

          JSON.parse(str)
        end

        # Deeply copies and freezes JSON-like values without mutating caller objects.
        #
        # @param value [Object]
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def deep_freeze(value)
          case value
          when Hash
            value.each_with_object({}) { |(k, v), out| out[deep_freeze(k)] = deep_freeze(v) }.freeze
          when Array
            value.map { |v| deep_freeze(v) }.freeze
          when String
            value.dup.freeze
          else
            value
          end
        end

        # Deeply copies mutable Hash/Array/String values.
        #
        # @param value [Object]
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def deep_dup(value)
          case value
          when Hash
            value.each_with_object({}) { |(k, v), out| out[deep_dup(k)] = deep_dup(v) }
          when Array
            value.map { |v| deep_dup(v) }
          when String
            value.dup
          else
            value
          end
        end

        # Checks that a string is valid UTF-8 or ASCII-only with an ASCII-compatible encoding.
        #
        # @param str [String]
        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def utf8_compatible?(str)
          str.encoding.ascii_compatible? && str.valid_encoding? &&
            (str.encoding == Encoding::UTF_8 || str.ascii_only?)
        end

        private

        # @api private
        # @since 0.1.0
        def check(value, depth:, ancestors:, path:)
          case value
          when nil, true, false, Integer
            nil
          when Float
            check_float(value, path)
          when String
            check_string(value, path)
          when Symbol
            check_string(value.name, path)
          when Array
            check_array(value, depth: depth, ancestors: ancestors, path: path)
          when Hash
            check_hash(value, depth: depth, ancestors: ancestors, path: path)
          else
            "#{path}: unsupported JSON value of type #{value.class}"
          end
        end

        # @api private
        # @since 0.1.0
        def check_float(value, path)
          return nil if value.finite?

          "#{path}: non-finite Float #{value.inspect} is not JSON-safe"
        end

        # @api private
        # @since 0.1.0
        def check_string(value, path)
          return nil if utf8_compatible?(value)

          "#{path}: invalid or non-UTF-8 string encoding (#{value.encoding.name})"
        end

        # @api private
        # @since 0.1.0
        def check_array(array, depth:, ancestors:, path:)
          return "#{path}: circular reference detected" if ancestors.key?(array)
          return "#{path}: nesting depth exceeds maximum of #{MAX_DEPTH}" if depth >= MAX_DEPTH

          ancestors[array] = true
          array.each_with_index do |item, index|
            err = check(item, depth: depth + 1, ancestors: ancestors, path: "#{path}[#{index}]")
            return err if err
          end
          nil
        ensure
          ancestors.delete(array)
        end

        # @api private
        # @since 0.1.0
        def check_hash(hash, depth:, ancestors:, path:)
          return "#{path}: circular reference detected" if ancestors.key?(hash)
          return "#{path}: nesting depth exceeds maximum of #{MAX_DEPTH}" if depth >= MAX_DEPTH

          ancestors[hash] = true
          hash.each do |key, val|
            key_err = check_hash_key(key, path)
            return key_err if key_err

            key_str = key.is_a?(Symbol) ? key.name : key
            val_err = check(val, depth: depth + 1, ancestors: ancestors, path: "#{path}.#{key_str}")
            return val_err if val_err
          end
          nil
        ensure
          ancestors.delete(hash)
        end

        # @api private
        # @since 0.1.0
        def check_hash_key(key, path)
          case key
          when String
            check_string(key, "#{path} key")
          when Symbol
            check_string(key.name, "#{path} key")
          else
            "#{path}: Hash key must be a String or Symbol, got #{key.class}"
          end
        end
      end
    end
  end
end
