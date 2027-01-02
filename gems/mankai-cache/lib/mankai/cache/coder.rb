# frozen_string_literal: true

require "json"
require "zlib"

module Mankai
  class Cache
    # Encodes entries into binary strings for stores, and back.
    #
    # Layout (format 2): format (1 byte), flags (1 byte; bit 0 = compressed, bit 1 = has expiry),
    # expiry (8-byte IEEE 754 double, 0.0 when has-expiry is unset), version length (2 bytes, up to
    # MAX_VERSION_BYTESIZE), version, then the serialized value, deflated when that makes it
    # smaller.
    #
    # Data that does not decode (another format, unknown flags, a class that no longer exists,
    # corruption) loads as nil, which callers treat as a miss.
    #
    # @api public
    # @since 0.1.0
    class Coder
      # @api private
      # @since 0.1.0
      FORMAT = 2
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
      # @since 0.2.0
      HAS_EXPIRY = 0b10
      # @api private
      # @since 0.2.0
      KNOWN_FLAGS = COMPRESSED | HAS_EXPIRY
      # Maximum encoded byte size for an entry's version (uint16 header field).
      #
      # @api public
      # @since 0.2.0
      MAX_VERSION_BYTESIZE = 65_535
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
        unless compress_threshold.is_a?(Integer) && compress_threshold >= 0
          raise ConfigurationError,
            "compress_threshold must be a non-negative Integer, got #{compress_threshold.inspect}"
        end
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
      # @raise [SerializationError] when the serializer cannot dump the value or the version exceeds
      #   MAX_VERSION_BYTESIZE bytes
      # @raise [ArgumentError] when entry.expires_at is neither nil nor a finite real Numeric
      #
      # @api public
      # @since 0.1.0
      def dump(entry)
        version = encode_version(entry.version)
        expires_at = encode_expires_at(entry.expires_at)
        payload, flags = encode_payload(entry.value)
        flags |= HAS_EXPIRY unless expires_at.nil?
        [FORMAT, flags, expires_at || 0.0, version.bytesize].pack(HEADER) << version << payload
      end

      # @return [Entry, nil] nil when the data does not decode
      #
      # @api public
      # @since 0.1.0
      def load(data)
        data = data.b
        format, flags, raw_expires_at, size = data.unpack(HEADER)
        return unless valid_header?(format, flags, size, data.bytesize)

        expires_at = decode_expires_at(flags, raw_expires_at)
        return if expires_at == :invalid

        version = data.byteslice(HEADER_SIZE, size).force_encoding(Encoding::UTF_8)
        payload = data.byteslice((HEADER_SIZE + size)..)
        payload = inflate(payload) if flags.anybits?(COMPRESSED)
        Entry.new(
          value: serializer.load(payload),
          expires_at: expires_at,
          version: version.empty? ? nil : version
        )
      rescue *LOAD_ERRORS
        nil
      end

      private

      # @api private
      # @since 0.2.0
      def encode_version(version)
        encoded = version.to_s.b
        if encoded.bytesize > MAX_VERSION_BYTESIZE
          raise SerializationError,
            "cache version is #{encoded.bytesize} bytes, exceeding the #{MAX_VERSION_BYTESIZE}-byte limit. " \
            "Use a shorter version string or hash it with a digest such as SHA-256"
        end

        encoded
      end

      # @api private
      # @since 0.2.0
      def encode_expires_at(expires_at)
        return nil if expires_at.nil?

        float = finite_float(expires_at)
        return float unless float.nil?

        raise ArgumentError, "expires_at must be a finite real Numeric or nil, got #{expires_at.inspect}"
      end

      # @api private
      # @since 0.2.0
      def finite_float(value)
        return unless value.is_a?(Numeric) && value.real? && value.respond_to?(:to_f)

        float = value.to_f
        float if float.is_a?(Float) && float.finite?
      rescue StandardError
        nil
      end

      # @api private
      # @since 0.2.0
      def encode_payload(value)
        payload = serialize(value)
        return [payload, 0] unless compress && payload.bytesize >= compress_threshold

        deflated = Zlib::Deflate.deflate(payload)
        deflated.bytesize < payload.bytesize ? [deflated, COMPRESSED] : [payload, 0]
      end

      # @api private
      # @since 0.2.0
      def valid_header?(format, flags, size, bytesize)
        format == FORMAT && size && !flags.anybits?(~KNOWN_FLAGS) && bytesize >= HEADER_SIZE + size
      end

      # @api private
      # @since 0.2.0
      def decode_expires_at(flags, raw_expires_at)
        if flags.anybits?(HAS_EXPIRY)
          raw_expires_at.finite? ? raw_expires_at : :invalid
        else
          raw_expires_at.zero? ? nil : :invalid
        end
      end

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
