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
          Validator.new.validate(value, 0)
          ::JSON.generate(value)
        end

        # @api public
        # @since 0.1.0
        def load(data)
          ::JSON.parse(data.dup.force_encoding(Encoding::UTF_8))
        end

        # Validates that a Ruby object graph is safe and acyclic for JSON serialization.
        #
        # @api private
        # @since 0.2.0
        class Validator
          # @api private
          # @since 0.2.0
          def initialize
            @seen = {}.compare_by_identity
          end

          # @api private
          # @since 0.2.0
          def validate(value, depth)
            raise SerializationError, "value exceeds maximum JSON nesting depth (#{MAX_DEPTH})" if depth > MAX_DEPTH

            case value
            when String, Integer, Float, TrueClass, FalseClass, NilClass
              nil
            when Array
              with_collection(value, depth) { validate_array(value, depth + 1) }
            when Hash
              with_collection(value, depth) { validate_hash(value, depth + 1) }
            else
              raise TypeError, "#{value.class} cannot be serialized as JSON"
            end
          end

          # @api private
          # @since 0.2.0
          def self.validate_hash_key(key)
            return if key.is_a?(String) || key.is_a?(Symbol)

            raise TypeError, "Hash key #{key.class} cannot be serialized as JSON"
          end

          private

          # @api private
          # @since 0.2.0
          def validate_array(array, depth)
            array.each { |item| validate(item, depth) }
          end

          # @api private
          # @since 0.2.0
          def validate_hash(hash, depth)
            hash.each do |key, item|
              self.class.validate_hash_key(key)
              validate(item, depth)
            end
          end

          # @api private
          # @since 0.2.0
          def with_collection(collection, depth)
            raise SerializationError, "value exceeds maximum JSON nesting depth (#{MAX_DEPTH})" if depth >= MAX_DEPTH
            raise SerializationError, "circular reference cannot be serialized as JSON" if @seen[collection]

            @seen[collection] = true
            yield
          ensure
            @seen.delete(collection)
          end
        end
      end
    end
  end
end
