# frozen_string_literal: true

require "dry/monads"
require "zeitwerk"

module Mankai
  # Time-ordered, prefixed identifiers. See README.md.
  #
  #   RUN = Mankai::ID::IdType.new(prefix: "run")
  #   RUN.generate                                  # => "run_01jf..."
  #   RUN.parse("run_01jf...")                       # => Success(Mankai::ID::Id)
  #   Mankai::ID.parse("evt-01jf...", delimiter: "-") # => Success(Mankai::ID::Id)
  #
  # @api public
  # @since 0.1.0
  module ID
    extend Dry::Monads[:result]

    # @api private
    # @since 0.1.0
    def self.gem_loader
      @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
        root = File.expand_path("..", __dir__)
        loader.tag = "mankai-id"
        loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-id.rb")
        loader.push_dir(root)
        loader.ignore(
          "#{root}/mankai-id.rb",
          "#{root}/mankai/id/{errors,version}.rb"
        )
        loader.inflector.inflect("id" => "ID", "ulid" => "ULID")
      end
    end

    gem_loader.setup
    require_relative "id/errors"
    require_relative "id/version"

    # A parsed id value: its prefix, its delimiter, and its lowercase ULID.
    #
    # @api public
    # @since 0.1.0
    Id = Data.define(:prefix, :delimiter, :ulid) do
      # @return [String] the id as prefix, delimiter and ULID
      #
      # @api public
      # @since 0.1.0
      def to_s
        "#{prefix}#{delimiter}#{ulid}"
      end

      # @return [Time, nil] the creation time of the ULID
      #
      # @api public
      # @since 0.1.0
      def time
        ULID.time(ulid)
      end
    end

    # The format every prefix must match: 1 to 63 lowercase ASCII letters.
    #
    # @api public
    # @since 0.1.0
    PREFIX_FORMAT = /\A[a-z]{1,63}\z/

    # The most characters a delimiter can have.
    #
    # @api public
    # @since 0.1.0
    MAX_DELIMITER_LENGTH = 8

    # Parses an id of an unknown type, given only its delimiter.
    #
    # @param str [String]
    # @param delimiter [String] what separates the prefix from the ULID
    # @return [Dry::Monads::Result] Success(Mankai::ID::Id), or Failure with `:invalid_type`,
    #   `:invalid_length`, `:wrong_delimiter`, `:missing_prefix`, `:invalid_prefix`, or the ULID
    #   parsing failure
    # @raise [Mankai::ID::ConfigurationError] when the delimiter is invalid
    #
    # @api public
    # @since 0.1.0
    def self.parse(str, delimiter: "_")
      validate_delimiter!(delimiter)
      return Failure(:invalid_type) unless str.is_a?(String)
      return Failure(:invalid_character) unless utf8_compatible?(str)
      return Failure(:invalid_length) if str.length <= ULID::LENGTH

      parse_prefix(str[0, str.length - ULID::LENGTH], delimiter).bind do |prefix|
        ULID.parse(str[-ULID::LENGTH..]).fmap do |value|
          Id.new(prefix: utf8_copy(prefix), delimiter: utf8_copy(delimiter), ulid: value)
        end
      end
    end

    # Checks that a string has an ASCII-compatible, valid encoding that is either UTF-8 or
    # ASCII-only.
    #
    # @param str [String]
    # @return [Boolean]
    #
    # @api private
    # @since 0.1.0
    def self.utf8_compatible?(str)
      str.encoding.ascii_compatible? && str.valid_encoding? &&
        (str.encoding == Encoding::UTF_8 || str.ascii_only?)
    end

    # Returns a frozen UTF-8 copy of a UTF-8-compatible string without mutating the input.
    #
    # @param str [String]
    # @return [String]
    #
    # @api private
    # @since 0.1.0
    def self.utf8_copy(str)
      String.new(str, encoding: Encoding::UTF_8).freeze
    end

    # Checks a prefix against {PREFIX_FORMAT}.
    #
    # @param prefix [Object]
    # @return [String] the prefix
    # @raise [Mankai::ID::ConfigurationError] when the prefix is invalid
    #
    # @api private
    # @since 0.1.0
    def self.validate_prefix!(prefix)
      unless prefix.is_a?(String)
        raise ConfigurationError,
          "prefix must be a String of 1 to 63 lowercase ASCII letters (a-z), got #{prefix.inspect}"
      end
      unless utf8_compatible?(prefix)
        raise ConfigurationError,
          "prefix must be a valid UTF-8 or ASCII String, " \
          "got #{prefix.encoding.name} encoding: #{prefix.inspect}"
      end
      if prefix.empty? || prefix.length > 63
        raise ConfigurationError,
          "prefix must be 1 to 63 characters, got #{prefix.length}: #{prefix.inspect}"
      end
      unless prefix.match?(PREFIX_FORMAT)
        raise ConfigurationError,
          "prefix must contain only lowercase ASCII letters (a-z), got #{prefix.inspect}"
      end

      prefix
    end

    # Checks a delimiter: a String of 0 to {MAX_DELIMITER_LENGTH} characters, without whitespace
    # or control characters.
    #
    # @param delimiter [Object]
    # @return [String] the delimiter
    # @raise [Mankai::ID::ConfigurationError] when the delimiter is invalid
    #
    # @api private
    # @since 0.1.0
    def self.validate_delimiter!(delimiter)
      unless delimiter.is_a?(String)
        raise ConfigurationError, "delimiter must be a String, got #{delimiter.inspect}"
      end
      unless utf8_compatible?(delimiter)
        raise ConfigurationError,
          "delimiter must be a valid UTF-8 or ASCII String, " \
          "got #{delimiter.encoding.name} encoding: #{delimiter.inspect}"
      end
      if delimiter.length > MAX_DELIMITER_LENGTH
        raise ConfigurationError,
          "delimiter must be at most #{MAX_DELIMITER_LENGTH} characters, " \
          "got #{delimiter.length}: #{delimiter.inspect}"
      end
      if delimiter.match?(/[\s[:cntrl:]]/)
        raise ConfigurationError,
          "delimiter must not contain whitespace or control characters, got #{delimiter.inspect}"
      end

      delimiter
    end

    # Extracts and validates the prefix from the portion of an id before the ULID.
    #
    # @param head [String]
    # @param delimiter [String]
    # @return [Dry::Monads::Result]
    #
    # @api private
    # @since 0.1.0
    def self.parse_prefix(head, delimiter)
      prefix = delimiter.empty? ? head : head.delete_suffix(delimiter)
      return Failure(:wrong_delimiter) if !delimiter.empty? && prefix == head
      return Failure(:missing_prefix) if prefix.empty?
      return Failure(:invalid_prefix) unless prefix.match?(PREFIX_FORMAT)

      Success(prefix)
    end
    private_class_method :parse_prefix
  end
end
