# frozen_string_literal: true

module Mankai
  module Workflows
    # Immutable CNCF-aligned error record persisted on faulted runs and failed activities.
    #
    # @api public
    # @since 0.1.0
    Problem = Data.define(:type, :status, :title, :detail, :instance, :details)

    # @api public
    # @since 0.1.0
    class Problem
      # Default HTTP-style status codes for core engine error types.
      #
      # @api public
      # @since 0.1.0
      CORE_STATUSES = {
        "timeout" => 408,
        "activity" => 500,
        "runtime" => 500,
        "validation" => 400,
        "configuration" => 400,
        "non_determinism" => 500,
        "history_too_large" => 500
      }.freeze

      # @api public
      # @since 0.1.0
      def initialize(type:, status:, title: nil, detail: nil, instance: nil, details: nil)
        unless type.is_a?(String) && !type.empty?
          raise ArgumentError, "Problem type must be a non-empty String, got #{type.inspect}"
        end
        unless status.is_a?(Integer)
          raise ArgumentError, "Problem status must be an Integer, got #{status.inspect}"
        end

        super(
          type: type.dup.freeze,
          status: status,
          title: freeze_optional_string(title),
          detail: freeze_optional_string(detail),
          instance: freeze_optional_string(instance),
          details: Values.deep_freeze(details)
        )
      end

      # Converts the problem to a JSON-safe Hash with string keys.
      #
      # @return [Hash{String => Object}]
      #
      # @api public
      # @since 0.1.0
      def to_h
        hash = {"type" => type, "status" => status}
        hash["title"] = title unless title.nil?
        hash["detail"] = detail unless detail.nil?
        hash["instance"] = instance unless instance.nil?
        hash["details"] = Values.deep_dup(details) unless details.nil?
        hash
      end

      class << self
        # Reconstructs a Problem from a parsed JSON Hash.
        #
        # @param hash [Hash, nil]
        # @return [Problem, nil]
        #
        # @api public
        # @since 0.1.0
        def from_h(hash)
          return nil if hash.nil?
          return hash if hash.is_a?(self)
          unless hash.is_a?(Hash)
            raise ArgumentError, "Problem.from_h expects a Hash, got #{hash.class}"
          end

          kwargs = %i[type status title detail instance details].each_with_object({}) do |key, out|
            out[key] = fetch_key(hash, key)
          end
          new(**kwargs)
        end

        # @api public
        # @since 0.1.0
        def timeout(detail: nil, title: "Timeout", instance: nil, details: nil)
          new(type: "timeout", status: 408, title: title, detail: detail, instance: instance, details: details)
        end

        # @api public
        # @since 0.1.0
        def activity(detail: nil, title: "Activity failed", instance: nil, details: nil)
          new(type: "activity", status: 500, title: title, detail: detail, instance: instance, details: details)
        end

        # @api public
        # @since 0.1.0
        def runtime(detail: nil, title: "Runtime error", instance: nil, details: nil)
          new(type: "runtime", status: 500, title: title, detail: detail, instance: instance, details: details)
        end

        # @api public
        # @since 0.1.0
        def validation(detail: nil, title: "Validation error", instance: nil, details: nil)
          new(type: "validation", status: 400, title: title, detail: detail, instance: instance, details: details)
        end

        # @api public
        # @since 0.1.0
        def configuration(detail: nil, title: "Configuration error", instance: nil, details: nil)
          new(type: "configuration", status: 400, title: title, detail: detail, instance: instance, details: details)
        end

        # @api public
        # @since 0.1.0
        def non_determinism(detail: nil, title: "Non-determinism detected", instance: nil, details: nil)
          new(type: "non_determinism", status: 500, title: title, detail: detail, instance: instance, details: details)
        end

        # @api public
        # @since 0.1.0
        def history_too_large(detail: nil, title: "History too large", instance: nil, details: nil)
          new(
            type: "history_too_large",
            status: 500,
            title: title,
            detail: detail,
            instance: instance,
            details: details
          )
        end

        # Builds a Problem for an unhandled Ruby exception.
        #
        # @param exception [Exception]
        # @param type [String]
        # @param status [Integer]
        # @return [Problem]
        #
        # @api private
        # @since 0.1.0
        def from_exception(exception, type: "runtime", status: CORE_STATUSES.fetch(type, 500), title: nil)
          klass = exception.class.name || exception.class.to_s
          msg = safe_utf8(exception.message.to_s)
          new(
            type: type,
            status: status,
            title: title || klass,
            detail: msg,
            details: {"exception" => klass, "message" => msg}
          )
        end

        private

        # @api private
        # @since 0.1.0
        def fetch_key(hash, key)
          str_key = key.name
          return hash[str_key] if hash.key?(str_key)

          hash[key]
        end

        # @api private
        # @since 0.1.0
        def safe_utf8(str)
          str.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        end
      end

      private

      # @api private
      # @since 0.1.0
      def freeze_optional_string(value)
        return nil if value.nil?

        value.to_s.dup.freeze
      end
    end
  end
end
