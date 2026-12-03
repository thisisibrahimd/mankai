# frozen_string_literal: true

module Mankai
  module Jobs
    # A serializable description of why a job did not succeed.
    #
    # @api public
    # @since 0.1.0
    ErrorInfo = Data.define(:class_name, :message, :backtrace) do
      # @api public
      # @since 0.1.0
      def self.from_exception(exception)
        new(
          class_name: exception.class.name,
          message: exception.message,
          backtrace: Array(exception.backtrace).first(50)
        )
      end

      # For a Failure returned (not raised) by a job.
      #
      # @api public
      # @since 0.1.0
      def self.from_failure(value)
        new(class_name: "Dry::Monads::Result::Failure", message: value.inspect, backtrace: [])
      end

      # @api public
      # @since 0.1.0
      def to_h
        {"class" => class_name, "message" => message, "backtrace" => backtrace}
      end
    end
  end
end
