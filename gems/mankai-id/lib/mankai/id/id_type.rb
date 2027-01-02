# frozen_string_literal: true

require "dry/monads"

module Mankai
  module ID
    # A declared id type: a lowercase prefix, a delimiter, and the ULIDs it generates.
    #
    #   RUN = Mankai::ID::IdType.new(prefix: "run")   # delimiter defaults to "_"
    #   RUN.generate                                  # => "run_01jf..."
    #   RUN.parse("run_01jf...")                       # => Success(Mankai::ID::Id)
    #
    # Instances are frozen value objects. Declaring one with an invalid prefix or delimiter
    # raises {Mankai::ID::ConfigurationError}.
    #
    # @api public
    # @since 0.1.0
    class IdType
      include Dry::Monads[:result]

      # @return [String] 1 to 63 lowercase ASCII letters
      #
      # @api public
      # @since 0.1.0
      attr_reader :prefix

      # @return [String] 0 to 8 characters, with no whitespace or control characters
      #
      # @api public
      # @since 0.1.0
      attr_reader :delimiter

      # @param prefix [String] 1 to 63 lowercase ASCII letters
      # @param delimiter [String] 0 to 8 characters, without whitespace or control characters
      # @raise [Mankai::ID::ConfigurationError] when either rule fails
      #
      # @api public
      # @since 0.1.0
      def initialize(prefix:, delimiter: "_")
        @prefix = ID.utf8_copy(ID.validate_prefix!(prefix))
        @delimiter = ID.utf8_copy(ID.validate_delimiter!(delimiter))
        freeze
      end

      # Generates an id of this type: the prefix, the delimiter, then a new ULID.
      #
      # @param time [Time, nil] see {ULID.generate}
      # @param random [#bytes, #rand, nil] see {ULID.generate}
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def generate(time: nil, random: nil)
        "#{prefix}#{delimiter}#{ULID.generate(time: time, random: random)}".freeze
      end

      # Parses an id of this type. The last 26 characters are the ULID; the rest must be exactly
      # the prefix followed by the delimiter.
      #
      # @param str [String]
      # @return [Dry::Monads::Result] Success(Mankai::ID::Id), or Failure with `:wrong_prefix`,
      #   `:wrong_delimiter`, or the ULID parsing failure
      #
      # @api public
      # @since 0.1.0
      def parse(str)
        return Failure(:invalid_type) unless str.is_a?(String)
        return Failure(:invalid_character) unless ID.utf8_compatible?(str)
        return Failure(:invalid_length) if str.length < ULID::LENGTH

        ulid = str[-ULID::LENGTH..]
        head = str[0, str.length - ULID::LENGTH]
        failure = head_failure(head)
        return failure if failure

        ULID.parse(ulid).fmap { |value| Id.new(prefix: prefix, delimiter: delimiter, ulid: value) }
      end

      # @param str [String]
      # @return [Boolean] whether `str` is a valid id of this type
      #
      # @api public
      # @since 0.1.0
      def valid?(str)
        parse(str).success?
      end

      # @param str [String]
      # @return [Time, nil] the creation time, or nil when `str` is not a valid id of this type
      #
      # @api public
      # @since 0.1.0
      def time(str)
        parse(str).fmap(&:time).value_or(nil)
      end

      # @return [Integer] the maximum length of an id of this type, for sizing storage columns
      #
      # @api public
      # @since 0.1.0
      def length
        prefix.length + delimiter.length + ULID::LENGTH
      end

      # @return [Boolean]
      #
      # @api public
      # @since 0.1.0
      def ==(other)
        other.is_a?(IdType) && other.prefix == prefix && other.delimiter == delimiter
      end
      alias_method :eql?, :==

      # @return [Integer]
      #
      # @api public
      # @since 0.1.0
      def hash
        [IdType, prefix, delimiter].hash
      end

      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def inspect
        "#<#{self.class} prefix=#{prefix.inspect} delimiter=#{delimiter.inspect}>"
      end

      private

      # @api private
      # @since 0.2.0
      def head_failure(head)
        return nil if head == "#{prefix}#{delimiter}"
        return Failure(:wrong_prefix) if !delimiter.empty? && head.end_with?(delimiter)
        return Failure(:wrong_prefix) unless head.start_with?(prefix)
        return Failure(:wrong_prefix) if head[prefix.length..].match?(/\A[a-z]/)

        Failure(:wrong_delimiter)
      end
    end
  end
end
