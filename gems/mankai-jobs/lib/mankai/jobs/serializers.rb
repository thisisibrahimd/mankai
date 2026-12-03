# frozen_string_literal: true

module Mankai
  module Jobs
    # Opt-in serializers. Each keeps the exact value, including a Time's UTC offset.
    #
    # @api public
    # @since 0.1.0
    module Serializers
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
          ::Time.iso8601(value)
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
          ::Date.iso8601(value)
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
          Kernel.BigDecimal(value)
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
          value.to_sym
        end
      end.new

      # @api public
      # @since 0.1.0
      ALL = [Time, Date, BigDecimal, Symbol].freeze
    end
  end
end
