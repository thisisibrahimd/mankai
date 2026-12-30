# frozen_string_literal: true

module Mankai
  module Sockets
    # What a channel's `receive` gets: the action name, its data and an optional reply reference.
    #
    # @api public
    # @since 0.1.0
    Message = Data.define(:name, :data, :ref) do
      # @api public
      # @since 0.1.0
      def initialize(name:, data: {}, ref: nil)
        raise ArgumentError, "message name must be a non-empty String" unless name.is_a?(String) && !name.empty?
        raise ArgumentError, "message data must be a Hash" unless data.is_a?(Hash)
        unless ref.nil? || (ref.is_a?(String) && !ref.empty?)
          raise ArgumentError, "message ref must be a non-empty String or nil"
        end

        super(name: name, data: data.dup.freeze, ref: ref)
        freeze
      end
    end
  end
end
