# frozen_string_literal: true

require "date"
require "time"
require_relative "errors"

module Mankai
  module Jobs
    # Opt-in serializers. Each keeps the exact value, including a Time's UTC offset.
    #
    # @api public
    # @since 0.1.0
    module Serializers
      # @api private
      # @since 0.3.0
      VALID_ENCODINGS = [Encoding::UTF_8, Encoding::US_ASCII].freeze
      private_constant :VALID_ENCODINGS

      # @api private
      # @since 0.3.0
      def self.validate_string(value, type)
        unless value.is_a?(::String)
          raise SerializationError, "invalid #{type} value #{value.inspect}: expected a String"
        end
        if value.encoding == Encoding::ASCII_8BIT
          raise SerializationError, "invalid #{type} value: binary (ASCII-8BIT) string is not allowed"
        end
        raise SerializationError, "invalid #{type} value: not valid #{value.encoding}" unless value.valid_encoding?
        unless VALID_ENCODINGS.include?(value.encoding)
          raise SerializationError, "invalid #{type} value: encoding #{value.encoding}, expected UTF-8"
        end

        value
      end

      # @api public
      # @since 0.1.0
      Time = Data.define do
        # @api public
        # @since 0.1.0
        def key
          "time"
        end

        # @api public
        # @since 0.1.0
        def match?(value)
          value.instance_of?(::Time)
        end

        # @api public
        # @since 0.1.0
        def dump(value)
          value.iso8601(9)
        end

        # @api public
        # @since 0.1.0
        def load(value)
          ::Time.iso8601(Serializers.validate_string(value, "Time"))
        rescue ArgumentError, EncodingError => exception
          raise SerializationError, "invalid Time value #{value.inspect}: #{exception.message}"
        end
      end.new

      # @api public
      # @since 0.1.0
      Date = Data.define do
        # @api public
        # @since 0.1.0
        def key
          "date"
        end

        # @api public
        # @since 0.1.0
        def match?(value)
          value.instance_of?(::Date)
        end

        # @api public
        # @since 0.1.0
        def dump(value)
          value.iso8601
        end

        # @api public
        # @since 0.1.0
        def load(value)
          ::Date.iso8601(Serializers.validate_string(value, "Date"))
        rescue ArgumentError, EncodingError => exception
          raise SerializationError, "invalid Date value #{value.inspect}: #{exception.message}"
        end
      end.new

      # @api public
      # @since 0.1.0
      BigDecimal = Data.define do
        # @api public
        # @since 0.1.0
        def key
          "big_decimal"
        end

        # @api public
        # @since 0.1.0
        def match?(value)
          defined?(::BigDecimal) ? value.is_a?(::BigDecimal) : false
        end

        # @api public
        # @since 0.1.0
        def dump(value)
          value.to_s
        end

        # @api public
        # @since 0.1.0
        def load(value)
          require "bigdecimal"
          Kernel.BigDecimal(Serializers.validate_string(value, "BigDecimal"))
        rescue ArgumentError, EncodingError => exception
          raise SerializationError, "invalid BigDecimal value #{value.inspect}: #{exception.message}"
        end
      end.new

      # @api public
      # @since 0.1.0
      Symbol = Data.define do
        # @api public
        # @since 0.1.0
        def key
          "symbol"
        end

        # @api public
        # @since 0.1.0
        def match?(value)
          value.is_a?(::Symbol)
        end

        # @api public
        # @since 0.1.0
        def dump(value)
          value.to_s
        end

        # @api public
        # @since 0.1.0
        def load(value)
          Serializers.validate_string(value, "Symbol").to_sym
        rescue ArgumentError, EncodingError => exception
          raise SerializationError, "invalid Symbol value #{value.inspect}: #{exception.message}"
        end
      end.new

      # @api public
      # @since 0.1.0
      ALL = [Time, Date, BigDecimal, Symbol].freeze
    end
  end
end
