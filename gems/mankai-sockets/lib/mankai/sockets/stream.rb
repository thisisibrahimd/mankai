# frozen_string_literal: true

module Mankai
  module Sockets
    # A colon-separated broadcast name, e.g. "chat:42". Built from parts so callers cannot put
    # a colon in one by accident. Names starting with "mankai." are reserved for the gem.
    #
    # @api public
    # @since 0.1.0
    Stream = Data.define(:name)

    # @api private
    # @since 0.1.0
    class Stream
      # @api private
      # @since 0.1.0
      MAX_BYTES = 255
      # @api private
      # @since 0.1.0
      RESERVED_PREFIX = "mankai."

      class << self
        # Builds a stream from parts, joined with ":".
        #
        # @param parts [Array<String, Symbol, Integer>]
        # @return [Stream]
        #
        # @api public
        # @since 0.1.0
        def of(*parts)
          raise ArgumentError, "a stream needs at least one part" if parts.empty?

          parts.each { |part| validate_part(part) }
          new(name: parts.map(&:to_s).join(":"))
        end

        private

        # @api private
        # @since 0.1.0
        def validate_part(part)
          unless part.is_a?(String) || part.is_a?(Symbol) || part.is_a?(Integer)
            raise ArgumentError, "stream parts must be Strings, Symbols or Integers"
          end

          text = part.to_s
          raise ArgumentError, "stream parts must be non-empty" if text.empty?

          return unless text.include?(":")

          raise ArgumentError, "stream parts cannot contain ':'"
        end
      end

      # @api public
      # @since 0.1.0
      def initialize(name:)
        raise ArgumentError, "stream name must be a non-empty String" unless name.is_a?(String) && !name.empty?
        raise ArgumentError, "stream name is longer than #{MAX_BYTES} bytes" if name.bytesize > MAX_BYTES

        if name.start_with?(RESERVED_PREFIX)
          raise ArgumentError, "stream names starting with #{RESERVED_PREFIX.inspect} are reserved"
        end

        super
        freeze
      end
    end
  end
end
