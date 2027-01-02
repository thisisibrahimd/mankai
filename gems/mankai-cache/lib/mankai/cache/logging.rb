# frozen_string_literal: true

module Mankai
  class Cache
    # Emits structured log entries when the injected logger supports keyword arguments (such as
    # Hanami::UniversalLogger) and tags, falling back cleanly for stdlib Logger.
    #
    # @api private
    # @since 0.2.0
    module Logging
      # Emits one log entry against a structured or stdlib logger.
      #
      # @api private
      # @since 0.2.0
      Emitter = Data.define(:logger, :tag, :message, :details) do
        # @api private
        # @since 0.2.0
        def emit(level)
          return unless logger

          with_tag do
            if structured?(level) && !details.empty?
              emit_structured(level)
            elsif structured?(level)
              logger.public_send(level, message)
            else
              logger.public_send(level, format_plain)
            end
          end
        end

        private

        # @api private
        # @since 0.2.0
        def emit_structured(level)
          logger.public_send(level, message, **details)
        rescue ArgumentError
          logger.public_send(level, format_plain)
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def with_tag(&block)
          logger.respond_to?(:tagged) ? logger.tagged(tag, &block) : yield
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def structured?(level)
          return false unless logger.respond_to?(level)

          logger.method(level).parameters.any? { |kind, _| kind == :keyrest }
        end

        # @api private
        # @since 0.2.0
        # :reek:ManualDispatch
        def format_plain
          prefix = logger.respond_to?(:tagged) ? "" : "[#{tag}] "
          return "#{prefix}#{message}" if details.empty?

          pairs = details.map { |key, value| "#{key}=#{value}" }.join(" ")
          "#{prefix}#{message} #{pairs}"
        end
      end

      module_function

      # @api private
      # @since 0.2.0
      def warn(logger, message, tag: "mankai-cache", **details)
        Emitter.new(logger: logger, tag: tag, message: message, details: details).emit(:warn)
      end

      # @api private
      # @since 0.2.0
      def error(logger, message, tag: "mankai-cache", **details)
        Emitter.new(logger: logger, tag: tag, message: message, details: details).emit(:error)
      end
    end
  end
end
