# frozen_string_literal: true

require "json"

module Mankai
  class Cache
    module Serializers
      # @api public
      # @since 0.1.0
      module JSON
        # @api private
        # @since 0.2.0
        MAX_DEPTH = 100
        private_constant :MAX_DEPTH

        module_function

        # @api public
        # @since 0.1.0
        def dump(value)
          validate!(value)
          ::JSON.generate(value)
        end

        # @api public
        # @since 0.1.0
        def load(data)
          ::JSON.parse(data.dup.force_encoding(Encoding::UTF_8))
        end

        # @api private
        # @since 0.2.0
        def validate!(value, depth: 0, seen: nil)
          raise SerializationError, "value exceeds maximum JSON nesting depth (#{MAX_DEPTH})" if depth > MAX_DEPTH

          case value
          when String, Integer, Float, TrueClass, FalseClass, NilClass
            nil
          when Array
            validate_collection(value, depth: depth, seen: seen) do |next_seen|
              value.each { |item| validate!(item, depth: depth + 1, seen: next_seen) }
            end
          when Hash
            validate_collection(value, depth: depth, seen: seen) do |next_seen|
              value.each do |key, item|
                unless key.is_a?(String) || key.is_a?(Symbol)
                  raise TypeError, "Hash key #{key.class} cannot be serialized as JSON"
                end

                validate!(item, depth: depth + 1, seen: next_seen)
              end
            end
          else
            raise TypeError, "#{value.class} cannot be serialized as JSON"
          end
        end

        # @api private
        # @since 0.2.0
        def validate_collection(collection, depth:, seen:)
          raise SerializationError, "value exceeds maximum JSON nesting depth (#{MAX_DEPTH})" if depth >= MAX_DEPTH

          seen ||= {}.compare_by_identity
          raise SerializationError, "circular reference cannot be serialized as JSON" if seen[collection]

          seen[collection] = true
          begin
            yield(seen)
          ensure
            seen.delete(collection)
          end
        end
      end
    end
  end
end
