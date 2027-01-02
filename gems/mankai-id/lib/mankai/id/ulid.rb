# frozen_string_literal: true

require "dry/monads"
require "securerandom"

module Mankai
  module ID
    # Lowercase ULIDs: 128-bit, time-ordered identifiers written as 26 characters of Crockford
    # base32.
    #
    #   Mankai::ID::ULID.generate                        # => "01jf8x6r3k9q2m5v7w4y0z1a2b"
    #   Mankai::ID::ULID.parse("01jf...")                # => Success("01jf...")
    #   Mankai::ID::ULID.time("01jf...")                 # => Time
    #
    # Parsing accepts only the lowercase canonical form. Use {.normalize} for input from outside.
    #
    # @api public
    # @since 0.1.0
    # :reek:TooManyConstants { max_constants: 10 }
    module ULID
      extend Dry::Monads[:result]

      # The lowercase Crockford base32 alphabet.
      #
      # @api public
      # @since 0.1.0
      ALPHABET = "0123456789abcdefghjkmnpqrstvwxyz"

      # The length of a canonical ULID, in characters.
      #
      # @api public
      # @since 0.1.0
      LENGTH = 26

      # The length of a ULID in bytes.
      #
      # @api public
      # @since 0.1.0
      BYTES = 16

      # Number of bits in the time component.
      #
      # @api private
      # @since 0.1.0
      TIME_BITS = 48

      # Number of bits in the random component.
      #
      # @api private
      # @since 0.1.0
      RANDOM_BITS = 80

      # @api private
      # @since 0.1.0
      MAX_RANDOM = (1 << RANDOM_BITS) - 1

      # @api private
      # @since 0.1.0
      MAX_TIMESTAMP = (1 << TIME_BITS) - 1

      # @api private
      # @since 0.1.0
      RANDOM_BYTES = RANDOM_BITS / 8

      # @api private
      # @since 0.1.0
      DECODING = Array.new(256).tap do |table|
        ALPHABET.each_byte.with_index { |byte, index| table[byte] = index }
      end.freeze

      @mutex = Mutex.new
      @pid = nil
      @last_ms = nil
      @last_random = nil

      class << self
        # Generates a ULID.
        #
        # Without arguments, generation is monotonic within this process: ids made in the same
        # millisecond are strictly increasing, across threads too. If the clock moves backwards,
        # the last timestamp is kept so that order is preserved. A forked child starts with fresh
        # state, so it never repeats an id that its parent generates.
        #
        # With both `time` and `random`, generation is deterministic: the id depends only on the
        # arguments, never on what this process generated before, so a replay can recreate it.
        # With only one of them, the other comes from `Time.now` or `SecureRandom`, and the id is
        # neither monotonic nor repeatable.
        #
        # @param time [Time, nil] the creation time (default: now)
        # @param random [#bytes, #rand, nil] the source of the 80 random bits (default:
        #   SecureRandom)
        # @return [String] a 26-character lowercase ULID
        # @raise [ArgumentError] when `time` is not a `Time` or `random` is invalid or returns
        #   out-of-range values
        # @raise [Mankai::ID::OverflowError] when the random part overflows within one
        #   millisecond, or the time does not fit in 48 bits
        #
        # @api public
        # @since 0.1.0
        def generate(time: nil, random: nil)
          if nil.equal?(time) && nil.equal?(random)
            monotonic_generate
          else
            encode((timestamp_ms(nil.equal?(time) ? Time.now : time) << RANDOM_BITS) | random_value(random))
          end
        end

        # Parses a lowercase ULID.
        #
        # @param str [String]
        # @return [Dry::Monads::Result] Success(the ULID), or Failure with `:invalid_length`,
        #   `:not_lowercase`, `:invalid_character` or `:overflow`
        #
        # @api public
        # @since 0.1.0
        def parse(str)
          failure = check_ulid_string(str)
          return failure if failure
          return Failure(:not_lowercase) if str.match?(/[A-Z]/)

          str.each_byte do |byte|
            return Failure(:invalid_character) unless DECODING[byte]
          end
          return Failure(:overflow) if DECODING[str.getbyte(0)] > 7

          Success(ID.utf8_copy(str))
        end

        # Converts an uppercase or mixed-case ULID to the lowercase canonical form.
        #
        # @param str [String]
        # @return [Dry::Monads::Result] Success(the lowercase ULID) or the parsing Failure
        #
        # @api public
        # @since 0.1.0
        def normalize(str)
          failure = check_ulid_string(str)
          return failure if failure

          parse(str.downcase(:ascii))
        end

        # Reads a ULID's creation time.
        #
        # @param str [String]
        # @return [Time, nil] the creation time in UTC with millisecond precision, or nil when
        #   `str` is not a valid ULID
        #
        # @api public
        # @since 0.1.0
        def time(str)
          result = parse(str)
          return nil unless result.success?

          milliseconds = decode(result.value!) >> RANDOM_BITS
          Time.at(Rational(milliseconds, 1000)).utc
        end

        # Converts a ULID to its 16-byte binary form.
        #
        # @param str [String]
        # @return [String] 16 bytes
        # @raise [Mankai::ID::InvalidIdError] when `str` is not a valid ULID
        #
        # @api public
        # @since 0.1.0
        def to_bytes(str)
          result = parse(str)
          unless result.success?
            raise InvalidIdError, "cannot convert #{str.inspect} to bytes: it is not a valid lowercase ULID"
          end

          value = decode(result.value!)
          [(value >> 64), (value & ((1 << 64) - 1))].pack("Q>Q>")
        end

        # Converts a 16-byte binary form to a ULID.
        #
        # @param bytes [String]
        # @return [String] the 26-character lowercase ULID
        # @raise [Mankai::ID::InvalidIdError] unless `bytes` is exactly 16 bytes
        #
        # @api public
        # @since 0.1.0
        def from_bytes(bytes)
          unless bytes.is_a?(String) && bytes.bytesize == BYTES
            raise InvalidIdError, "expected #{BYTES} bytes, got #{bytes.inspect}"
          end

          high, low = bytes.unpack("Q>Q>")
          encode((high << 64) | low)
        end

        # Clears the monotonic state. For test suites only.
        #
        # @api private
        # @since 0.1.0
        def reset!
          @mutex.synchronize do
            @pid = nil
            @last_ms = nil
            @last_random = nil
          end
        end

        # @api private
        # @since 0.1.0
        def encode(value)
          unless value.is_a?(Integer) && value >= 0 && value < (1 << 128)
            raise OverflowError, "#{value.inspect} does not fit in 128 bits"
          end

          chars = Array.new(LENGTH)
          (LENGTH - 1).downto(0) do |index|
            chars[index] = ALPHABET[value & 31]
            value >>= 5
          end
          chars.join.freeze
        end

        # @api private
        # @since 0.1.0
        def decode(str)
          str.each_byte.reduce(0) { |value, byte| (value << 5) | DECODING.fetch(byte) }
        end

        private

        # @api private
        # @since 0.1.0
        def check_ulid_string(str)
          return Failure(:invalid_character) unless str.is_a?(String) && ID.utf8_compatible?(str)
          return Failure(:invalid_length) unless str.bytesize == LENGTH
          return Failure(:invalid_character) unless str.ascii_only?

          nil
        end

        # @api private
        # @since 0.1.0
        def monotonic_generate
          @mutex.synchronize do
            # A forked child inherits its parent's state. Continuing from it would repeat the
            # ids the parent generates next, so the first call in a new process starts over.
            if @pid != Process.pid
              @pid = Process.pid
              @last_ms = nil
              @last_random = nil
            end

            milliseconds = timestamp_ms(Time.now)
            if !@last_ms || milliseconds > @last_ms
              @last_ms = milliseconds
              @last_random = random_value(nil)
            else
              @last_random += 1
              if @last_random > MAX_RANDOM
                raise OverflowError,
                  "the random part overflowed within one millisecond; generate fewer than 2^80 ids per millisecond"
              end
            end

            encode((@last_ms << RANDOM_BITS) | @last_random)
          end
        end

        # @api private
        # @since 0.1.0
        def timestamp_ms(time)
          unless kind?(time, Time)
            raise ArgumentError, "time must be a Time, got #{describe(time)}"
          end

          milliseconds = (time.to_r * 1000).floor
          unless milliseconds >= 0 && milliseconds <= MAX_TIMESTAMP
            raise OverflowError, "#{time.inspect} does not fit in #{TIME_BITS} bits of milliseconds"
          end

          milliseconds
        end

        # @api private
        # @since 0.1.0
        def random_value(random)
          if nil.equal?(random)
            decode_random_bytes(SecureRandom.bytes(RANDOM_BYTES))
          elsif accepts_one_argument?(random, :bytes)
            decode_random_bytes(random.bytes(RANDOM_BYTES))
          elsif accepts_one_argument?(random, :rand)
            validate_random_integer(random.rand(1 << RANDOM_BITS))
          else
            raise ArgumentError, "random must respond to #bytes or #rand, got #{describe(random)}"
          end
        end

        # @api private
        # @since 0.1.0
        def accepts_one_argument?(object, method_name)
          return false unless responds_to?(object, method_name)

          method =
            if kind?(object, Kernel)
              Kernel.instance_method(:method).bind_call(object, method_name)
            else
              object.method(method_name)
            end
          parameters_accept_one_argument?(method.parameters)
        rescue NameError
          true
        end

        # @api private
        # @since 0.1.0
        # :reek:ManualDispatch
        def responds_to?(object, method_name)
          object.respond_to?(method_name)
        rescue NoMethodError
          false
        end

        # @api private
        # @since 0.1.0
        def parameters_accept_one_argument?(params)
          return false if params.any? { |type, _| type == :keyreq }

          required = params.count { |type, _| type == :req }
          optional = params.count { |type, _| type == :opt }
          rest = params.any? { |type, _| type == :rest }
          required <= 1 && (rest || required + optional >= 1)
        end

        # @api private
        # @since 0.1.0
        def decode_random_bytes(bytes)
          unless kind?(bytes, String) && bytes.bytesize == RANDOM_BYTES
            raise ArgumentError, "random#bytes must return a #{RANDOM_BYTES}-byte String, got #{describe(bytes)}"
          end

          high, low = bytes.unpack("Q>n")
          (high << 16) | low
        end

        # @api private
        # @since 0.1.0
        def validate_random_integer(value)
          unless kind?(value, Integer) && value >= 0 && value <= MAX_RANDOM
            raise ArgumentError, "random#rand must return an Integer in 0..#{MAX_RANDOM}, got #{describe(value)}"
          end

          value
        end

        # @api private
        # @since 0.1.0
        def kind?(value, klass)
          Module.instance_method(:===).bind_call(klass, value)
        end

        # @api private
        # @since 0.1.0
        def describe(value)
          value.inspect
        rescue NoMethodError
          "#<BasicObject>"
        end
      end
    end
  end
end
