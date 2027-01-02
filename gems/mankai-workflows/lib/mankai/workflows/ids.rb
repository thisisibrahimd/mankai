# frozen_string_literal: true

require "dry/monads"
require "mankai/id"
require "securerandom"

module Mankai
  module Workflows
    # Prefixed ULID generators and validators for workflow runs, default workflow ids, and signals.
    #
    # @api public
    # @since 0.1.0
    class IDs
      include Dry::Monads[:result]

      # Default delimiter separating id prefixes from ULIDs.
      #
      # @api public
      # @since 0.1.0
      DEFAULT_DELIMITER = "_"

      # Maximum allowed length for a caller-supplied workflow id.
      #
      # @api public
      # @since 0.1.0
      MAX_WORKFLOW_ID_LENGTH = 255

      # Column length for engine-generated run ids, assuming the longest allowed delimiter (8 chars).
      #
      # @api public
      # @since 0.1.0
      RUN_ID_COLUMN_LENGTH = 3 + Mankai::ID::MAX_DELIMITER_LENGTH + Mankai::ID::ULID::LENGTH

      # Column length for engine-generated signal ids, assuming the longest allowed delimiter (8 chars).
      #
      # @api public
      # @since 0.1.0
      SIGNAL_ID_COLUMN_LENGTH = 3 + Mankai::ID::MAX_DELIMITER_LENGTH + Mankai::ID::ULID::LENGTH

      # Maximum allowed length for a caller-supplied or generated update id.
      #
      # @api public
      # @since 0.1.0
      MAX_UPDATE_ID_LENGTH = 255

      # @return [String]
      #
      # @api public
      # @since 0.1.0
      attr_reader :delimiter

      # @return [Mankai::ID::IdType]
      #
      # @api public
      # @since 0.1.0
      attr_reader :run_type

      # @return [Mankai::ID::IdType]
      #
      # @api public
      # @since 0.1.0
      attr_reader :workflow_type

      # @return [Mankai::ID::IdType]
      #
      # @api public
      # @since 0.1.0
      attr_reader :signal_type

      # @return [Mankai::ID::IdType]
      #
      # @api public
      # @since 0.1.0
      attr_reader :update_type

      # @param delimiter [String] delimiter between prefix and ULID (0..8 chars, no whitespace/control)
      # @raise [Mankai::Workflows::ConfigurationError] when delimiter is invalid
      #
      # @api public
      # @since 0.1.0
      def initialize(delimiter: DEFAULT_DELIMITER)
        @run_type = Mankai::ID::IdType.new(prefix: "run", delimiter: delimiter)
        @workflow_type = Mankai::ID::IdType.new(prefix: "wf", delimiter: delimiter)
        @signal_type = Mankai::ID::IdType.new(prefix: "sig", delimiter: delimiter)
        @update_type = Mankai::ID::IdType.new(prefix: "upd", delimiter: delimiter)
        @delimiter = @run_type.delimiter
        @monotonic_mutex = Mutex.new
        @monotonic_pid = Process.pid
        @last_run_ms = nil
        @last_run_random = nil
      rescue Mankai::ID::ConfigurationError => exception
        raise ConfigurationError, "Invalid id_delimiter #{delimiter.inspect}: #{exception.message}", cause: exception
      end

      # Generates a strictly increasing run id. When `random` is omitted, ids generated within the
      # same millisecond (including under a fixed virtual clock) increment monotonically and reset
      # safely across `Process.fork`.
      #
      # @param time [Time, nil]
      # @param random [#bytes, #rand, nil]
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def generate_run_id(time: nil, random: nil)
        return @run_type.generate(time: time, random: random) unless random.nil?
        return @run_type.generate if time.nil?

        monotonic_prefixed_id(@run_type, time)
      end

      # @param time [Time, nil]
      # @param random [#bytes, #rand, nil]
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def generate_workflow_id(time: nil, random: nil)
        @workflow_type.generate(time: time, random: random)
      end

      # @param time [Time, nil]
      # @param random [#bytes, #rand, nil]
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def generate_signal_id(time: nil, random: nil)
        @signal_type.generate(time: time, random: random)
      end

      # @param time [Time, nil]
      # @param random [#bytes, #rand, nil]
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def generate_update_id(time: nil, random: nil)
        @update_type.generate(time: time, random: random)
      end

      # Generates a deterministic, unprefixed lowercase ULID from the run's clock and RNG.
      #
      # @param time [Time]
      # @param random [#bytes, #rand]
      # @return [String]
      #
      # @api public
      # @since 0.1.0
      def deterministic_ulid(time:, random:)
        Mankai::ID::ULID.generate(time: time, random: random)
      end

      # Validates a caller-supplied workflow id.
      #
      # @param workflow_id [Object]
      # @return [Dry::Monads::Result] Success(frozen UTF-8 String) or Failure(:invalid_workflow_id)
      #
      # @api public
      # @since 0.1.0
      def validate_workflow_id(workflow_id)
        return Failure(:invalid_workflow_id) unless workflow_id.is_a?(String)
        return Failure(:invalid_workflow_id) unless utf8_compatible?(workflow_id)
        return Failure(:invalid_workflow_id) if workflow_id.empty? || workflow_id.length > MAX_WORKFLOW_ID_LENGTH
        return Failure(:invalid_workflow_id) if workflow_id.include?("\x00")

        Success(String.new(workflow_id, encoding: Encoding::UTF_8).freeze)
      end

      # Validates a caller-supplied update id.
      #
      # @param update_id [Object]
      # @return [Dry::Monads::Result] Success(frozen UTF-8 String) or Failure(:invalid_update_id)
      #
      # @api public
      # @since 0.1.0
      def validate_update_id(update_id)
        return Failure(:invalid_update_id) unless update_id.is_a?(String)
        return Failure(:invalid_update_id) unless utf8_compatible?(update_id)
        return Failure(:invalid_update_id) if update_id.empty? || update_id.length > MAX_UPDATE_ID_LENGTH
        return Failure(:invalid_update_id) if update_id.include?("\x00")

        Success(String.new(update_id, encoding: Encoding::UTF_8).freeze)
      end

      # Validates a run id string before querying storage.
      #
      # @param run_id [Object]
      # @return [Dry::Monads::Result] Success(frozen UTF-8 String) or Failure(:invalid_run_id)
      #
      # @api public
      # @since 0.1.0
      def validate_run_id(run_id)
        return Failure(:invalid_run_id) unless run_id.is_a?(String)
        return Failure(:invalid_run_id) unless utf8_compatible?(run_id)
        return Failure(:invalid_run_id) if run_id.empty? || run_id.length > RUN_ID_COLUMN_LENGTH
        return Failure(:invalid_run_id) if run_id.include?("\x00")

        Success(String.new(run_id, encoding: Encoding::UTF_8).freeze)
      end

      private

      # @api private
      # @since 0.1.0
      def monotonic_prefixed_id(id_type, time)
        ms = (time.getutc.to_r * 1000).floor
        @monotonic_mutex.synchronize do
          if @monotonic_pid != Process.pid
            @monotonic_pid = Process.pid
            @last_run_ms = nil
            @last_run_random = nil
          end

          if @last_run_ms.nil? || ms > @last_run_ms
            @last_run_ms = ms
            @last_run_random = SecureRandom.random_number(1 << Mankai::ID::ULID::RANDOM_BITS)
          else
            @last_run_random += 1
            if @last_run_random > Mankai::ID::ULID::MAX_RANDOM
              @last_run_ms += 1
              @last_run_random = 0
            end
          end

          ulid = Mankai::ID::ULID.encode((@last_run_ms << Mankai::ID::ULID::RANDOM_BITS) | @last_run_random)
          "#{id_type.prefix}#{id_type.delimiter}#{ulid}".freeze
        end
      end

      # @api private
      # @since 0.1.0
      def utf8_compatible?(str)
        str.encoding.ascii_compatible? && str.valid_encoding? &&
          (str.encoding == Encoding::UTF_8 || str.ascii_only?)
      end
    end
  end
end
