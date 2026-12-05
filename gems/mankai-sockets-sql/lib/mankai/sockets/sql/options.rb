# frozen_string_literal: true

require "dry/schema"

module Mankai
  module Sockets
    module SQL
      # Validates and fills in defaults for the options given to SQL.backend.
      #
      # @api private
      # @since 0.1.0
      module Options
        # @api private
        # @since 0.1.0
        DEFAULTS = {
          gateway: "db.gateway",
          table: :sockets_messages,
          polling_interval: 0.1,
          batch_size: 500,
          retention: 86_400,
          trim_every: 100,
          trim_batch_size: 200,
          trim: :thread,
          silence_polling: true
        }.freeze

        # @api private
        # @since 0.1.0
        Schema = Dry::Schema.define do
          config.validate_keys = true
          optional(:gateway)
          optional(:table)
          optional(:polling_interval).filled(:float, gt?: 0)
          optional(:batch_size).filled(:integer, gt?: 0)
          optional(:retention).filled(:integer, gt?: 0)
          optional(:trim_every).filled(:integer, gt?: 0)
          optional(:trim_batch_size).filled(:integer, gt?: 0)
          optional(:trim).filled(:symbol, included_in?: %i[thread inline])
          optional(:silence_polling).filled(:bool)
        end

        module_function

        # @return [Hash] options with defaults
        # @raise [ConfigurationError] for unknown or invalid options
        #
        # @api private
        # @since 0.1.0
        def call(raw)
          options = raw.to_h
          options[:polling_interval] = options[:polling_interval].to_f if options[:polling_interval].is_a?(Integer)
          if options.key?(:table) && !(options[:table].is_a?(String) || options[:table].is_a?(Symbol))
            raise ConfigurationError, "mankai-sockets-sql table must be a String or Symbol"
          end

          result = Schema.call(options)
          if result.failure?
            raise ConfigurationError, "invalid mankai-sockets-sql options: #{result.errors.to_h}"
          end

          DEFAULTS.merge(result.to_h)
        end
      end
    end
  end
end
