# frozen_string_literal: true

require "json"

module Mankai
  class Cache
    module Serializers
      # @api public
      # @since 0.1.0
      module JSON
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
        def validate!(value)
          case value
          when String, Integer, Float, TrueClass, FalseClass, NilClass
            nil
          when Array
            value.each { |item| validate!(item) }
          when Hash
            value.each do |key, item|
              unless key.is_a?(String) || key.is_a?(Symbol)
                raise TypeError, "Hash key #{key.class} cannot be serialized as JSON"
              end

              validate!(item)
            end
          else
            raise TypeError, "#{value.class} cannot be serialized as JSON"
          end
        end
      end
    end
  end
end
