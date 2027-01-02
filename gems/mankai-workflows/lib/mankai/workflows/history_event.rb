# frozen_string_literal: true

require "time"

module Mankai
  module Workflows
    # Immutable event record in a workflow run's append-only history.
    #
    # @api public
    # @since 0.1.0
    HistoryEvent = Data.define(:seq, :type, :data, :recorded_at)

    # @api public
    # @since 0.1.0
    class HistoryEvent
      # @api public
      # @since 0.1.0
      def initialize(seq:, type:, data: {}, recorded_at: nil)
        super(
          seq: seq,
          type: type.to_s.dup.freeze,
          data: Values.deep_freeze(data || {}),
          recorded_at: normalize_time(recorded_at)
        )
      end

      # Serializes this event to the JSON replay format.
      #
      # @return [Hash{String => Object}]
      #
      # @api public
      # @since 0.1.0
      def to_h
        {
          "seq" => seq,
          "type" => type,
          "data" => Values.deep_dup(data),
          "recorded_at" => recorded_at&.iso8601(6)
        }
      end

      class << self
        # Reconstructs a HistoryEvent from a parsed JSON Hash.
        #
        # @param hash [Hash]
        # @return [HistoryEvent]
        #
        # @api public
        # @since 0.1.0
        def from_h(hash)
          return hash if hash.is_a?(self)
          unless hash.is_a?(Hash)
            raise ArgumentError, "HistoryEvent.from_h expects a Hash, got #{hash.class}"
          end

          new(
            seq: fetch_field(hash, :seq),
            type: fetch_field(hash, :type),
            data: fetch_field(hash, :data) || {},
            recorded_at: parse_time(fetch_field(hash, :recorded_at))
          )
        end

        private

        # @api private
        # @since 0.1.0
        def fetch_field(hash, key)
          str_key = key.name
          return hash[str_key] if hash.key?(str_key)

          hash[key]
        end

        # @api private
        # @since 0.1.0
        def parse_time(value)
          return nil if value.nil?
          return value.getutc if value.is_a?(Time)

          Time.iso8601(value.to_s).getutc
        end
      end

      private

      # @api private
      # @since 0.1.0
      def normalize_time(value)
        return nil if value.nil?
        return value.getutc if value.is_a?(Time)

        Time.iso8601(value.to_s).getutc
      end
    end
  end
end
