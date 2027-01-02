# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable activity timeout configuration (in seconds).
    #
    # @api public
    # @since 0.1.0
    Timeouts = Data.define(:schedule_to_start, :start_to_close, :schedule_to_close, :heartbeat)

    # @api public
    # @since 0.1.0
    class Timeouts
      # Maximum allowed timeout duration in seconds (1 year).
      #
      # @api private
      # @since 0.1.0
      MAX_SECONDS = 31_536_000.0

      # @api public
      # @since 0.1.0
      def initialize(schedule_to_start: nil, start_to_close: nil, schedule_to_close: nil, heartbeat: nil)
        super(
          schedule_to_start: validate_timeout!(schedule_to_start, :schedule_to_start),
          start_to_close: validate_timeout!(start_to_close, :start_to_close),
          schedule_to_close: validate_timeout!(schedule_to_close, :schedule_to_close),
          heartbeat: validate_timeout!(heartbeat, :heartbeat)
        )
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def any?
        !schedule_to_start.nil? || !start_to_close.nil? || !schedule_to_close.nil? || !heartbeat.nil?
      end

      # @return [Hash{String => Float, nil}]
      #
      # @api private
      # @since 0.1.0
      def to_h
        {
          "schedule_to_start" => schedule_to_start,
          "start_to_close" => start_to_close,
          "schedule_to_close" => schedule_to_close,
          "heartbeat" => heartbeat
        }
      end

      class << self
        # @param value [Timeouts, Hash, nil]
        # @return [Timeouts]
        #
        # @api public
        # @since 0.1.0
        def coerce(value)
          return value if value.is_a?(self)
          return new if value.nil?
          unless value.is_a?(Hash)
            raise ArgumentError, "timeouts must be a Timeouts, Hash, or nil, got #{value.class}"
          end

          from_h(value)
        end

        # @param hash [Hash]
        # @return [Timeouts]
        #
        # @api private
        # @since 0.1.0
        def from_h(hash)
          return hash if hash.is_a?(self)

          heartbeat_value = fetch_opt(hash, :heartbeat)
          heartbeat_value = fetch_opt(hash, :heartbeat_timeout) if heartbeat_value.nil?
          new(
            schedule_to_start: fetch_opt(hash, :schedule_to_start),
            start_to_close: fetch_opt(hash, :start_to_close),
            schedule_to_close: fetch_opt(hash, :schedule_to_close),
            heartbeat: heartbeat_value
          )
        end

        private

        # @api private
        # @since 0.1.0
        def fetch_opt(hash, key)
          return hash[key] if hash.key?(key)
          return hash[key.name] if hash.key?(key.name)

          nil
        end
      end

      private

      # @api private
      # @since 0.1.0
      def validate_timeout!(value, name)
        return nil if value.nil?
        unless (value.is_a?(Integer) || value.is_a?(Float)) && value.finite? && value.positive? && value <= MAX_SECONDS
          raise ArgumentError, "#{name} must be a finite positive number <= #{MAX_SECONDS}, got #{value.inspect}"
        end

        value.to_f
      end
    end
  end
end
