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

      # Default cap on decompressed entry payloads (16 MiB) to defend against decompression bombs.
      #
      # @api public
      # @since 0.2.0
      DEFAULT_MAX_DECOMPRESSED_SIZE = 16 * 1024 * 1024

      # @api public
      # @since 0.1.0
      attr_reader :serializer, :compress, :compress_threshold, :max_decompressed_size

      # @param serializer [:json, :marshal, #dump, #load] see Serializers
      # @param compress [Boolean] deflate values of at least compress_threshold bytes
      # @param max_decompressed_size [Integer] maximum allowed decompressed payload size in bytes
      #
      # @api public
      # @since 0.1.0
      def initialize(
        serializer: :json,
        compress: true,
        compress_threshold: 1024,
        max_decompressed_size: DEFAULT_MAX_DECOMPRESSED_SIZE
      )
        unless max_decompressed_size.is_a?(Integer) && max_decompressed_size.positive?
          raise ConfigurationError,
            "max_decompressed_size must be a positive Integer, got #{max_decompressed_size.inspect}"
        end

        @serializer = Serializers.resolve(serializer)
        @compress = compress
        @compress_threshold = compress_threshold
        @max_decompressed_size = max_decompressed_size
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
        payload = inflate(payload) if flags.anybits?(COMPRESSED)
        Entry.new(
          value: serializer.load(payload),
          expires_at: expires_at.zero? ? nil : expires_at,
          version: version.empty? ? nil : version
        )
      rescue *LOAD_ERRORS
        nil
      end

      private

      # Streams decompression and aborts if the output would exceed max_decompressed_size.
      #
      # @api private
      # @since 0.2.0
      def inflate(payload)
        stream = Zlib::Inflate.new
        output = String.new(encoding: Encoding::BINARY)
        stream.inflate(payload) { |chunk| append_chunk(output, chunk) }
        append_chunk(output, stream.finish)
        output
      ensure
        stream&.close
      end

      # @api private
      # @since 0.2.0
      def append_chunk(output, chunk)
        if output.bytesize + chunk.bytesize > max_decompressed_size
          raise Zlib::DataError, "decompressed cache entry exceeds #{max_decompressed_size} bytes"
        end

        output << chunk
      end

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
