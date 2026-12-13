# frozen_string_literal: true

require "json"
require "zlib"

module Mankai
  class Cache
    # Encodes entries into binary strings for stores, and back.
    #
    # Layout: format (1 byte), flags (1 byte), expiry (8-byte double, 0 for none), version length
    # (2 bytes), version, then the serialized value, deflated when that makes it smaller.
    #
    # Data that does not decode (another format, a class that no longer exists, corruption)
    # loads as nil, which callers treat as a miss.
    #
    # @api public
    # @since 0.1.0
    class Coder
      # @api private
      # @since 0.1.0
      FORMAT = 1
      # @api private
      # @since 0.1.0
      HEADER = "CCGn"
      # @api private
      # @since 0.1.0
      HEADER_SIZE = 12
      # @api private
      # @since 0.1.0
      COMPRESSED = 0b1
      # @api private
      # @since 0.1.0
      LOAD_ERRORS = [ArgumentError, TypeError, EncodingError, Zlib::Error, ::JSON::ParserError].freeze
      # @api private
      # @since 0.1.0
      DUMP_ERRORS = [TypeError, ::JSON::GeneratorError].freeze

      # @api public
      # @since 0.1.0
      attr_reader :serializer, :compress, :compress_threshold

      # @param serializer [:marshal, :json, #dump, #load] see Serializers
      # @param compress [Boolean] deflate values of at least compress_threshold bytes
      #
      # @api public
      # @since 0.1.0
      def initialize(serializer: :marshal, compress: true, compress_threshold: 1024)
        @serializer = Serializers.resolve(serializer)
        @compress = compress
        @compress_threshold = compress_threshold
      end

      # @return [String] binary
      # @raise [SerializationError] when the serializer cannot dump the value
      #
      # @api public
      # @since 0.1.0
      def dump(entry)
        payload = serialize(entry.value)
        flags = 0
        if compress && payload.bytesize >= compress_threshold
          deflated = Zlib::Deflate.deflate(payload)
          payload, flags = deflated, COMPRESSED if deflated.bytesize < payload.bytesize
        end
        version = entry.version.to_s.b
        [FORMAT, flags, entry.expires_at || 0.0, version.bytesize].pack(HEADER) << version << payload
      end

      # @return [Entry, nil] nil when the data does not decode
      #
      # @api public
      # @since 0.1.0
      def load(data)
        data = data.b
        format, flags, expires_at, size = data.unpack(HEADER)
        return unless format == FORMAT && size && data.bytesize >= HEADER_SIZE + size

        version = data.byteslice(HEADER_SIZE, size).force_encoding(Encoding::UTF_8)
        payload = data.byteslice((HEADER_SIZE + size)..)
        payload = Zlib::Inflate.inflate(payload) if flags.anybits?(COMPRESSED)
        Entry.new(
          value: serializer.load(payload),
          expires_at: expires_at.zero? ? nil : expires_at,
          version: version.empty? ? nil : version
        )
      rescue *LOAD_ERRORS
        nil
      end

      private

      # @api private
      # @since 0.1.0
      def serialize(value)
        serializer.dump(value).b
      rescue *DUMP_ERRORS => exception
        raise SerializationError, "cannot cache #{value.class} with #{serializer} (#{exception.message}). Cache " \
          "plain data instead, such as a struct's to_h, or configure a serializer that can dump it"
      end
    end
  end
end
