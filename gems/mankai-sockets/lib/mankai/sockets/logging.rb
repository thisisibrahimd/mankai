# frozen_string_literal: true

module Mankai
  module Sockets
    # Emits structured log entries when the injected logger supports keyword arguments (such as
    # Hanami::UniversalLogger) and tags, falling back cleanly for stdlib Logger.
    #
    # @api private
    # @since 0.1.0
    module Logging
      module_function

      # @api private
      # @since 0.1.0
      def info(logger, message, **details)
        emit(logger, :info, message, details)
      end

      # @api private
      # @since 0.1.0
      def warn(logger, message, **details)
        emit(logger, :warn, message, details)
      end

      # @api private
      # @since 0.1.0
      def emit(logger, level, message, details)
        return unless logger

        with_tag(logger) do
          if structured?(logger, level)
            logger.public_send(level, message, **details)
          else
            logger.public_send(level, format_plain(logger, message, details))
          end
        end
      end

      # @api private
      # @since 0.1.0
      def with_tag(logger, &block)
        logger.respond_to?(:tagged) ? logger.tagged("mankai-sockets", &block) : yield
      end

      # @api private
      # @since 0.1.0
      def structured?(logger, level)
        return false unless logger.respond_to?(level)

        logger.method(level).parameters.any? { |kind, _| kind == :keyrest }
      end

      # @api private
      # @since 0.1.0
      def format_plain(logger, message, details)
        prefix = logger.respond_to?(:tagged) ? "" : "[mankai-sockets] "
        return "#{prefix}#{message}" if details.empty?

        pairs = details.map { |key, value| "#{key}=#{value}" }.join(" ")
        "#{prefix}#{message} #{pairs}"
      end
    end
  end
end
