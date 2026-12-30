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
        # Strict SQL table identifier pattern (lowercase ASCII letters, digits, underscores).
        #
        # @api private
        # @since 0.1.0
        VALID_TABLE = /\A[a-z_][a-z0-9_]*\z/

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
          silence_polling: true,
          late_commit_window: 5.0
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
          optional(:late_commit_window).filled(:float, gt?: 0)
        end

        module_function

        # Validates that a SQL table identifier is safe for queries and ERB migration templates.
        #
        # @param table [Symbol, String]
        # @return [Symbol]
        # @raise [ConfigurationError]
        #
        # @api private
        # @since 0.1.0
        def validate_table!(table)
          unless (table.is_a?(String) || table.is_a?(Symbol)) && table.to_s.match?(VALID_TABLE)
            raise ConfigurationError,
              "mankai-sockets-sql table must match #{VALID_TABLE.inspect}, got #{table.inspect}"
          end

          table.to_sym
        end

        # @return [Hash] frozen options with defaults
        # @raise [ConfigurationError] for unknown or invalid options
        #
        # @api private
        # @since 0.1.0
        def call(raw)
          options = raw.to_h
          %i[polling_interval late_commit_window].each do |key|
            options[key] = options[key].to_f if options[key].is_a?(Integer)
          end
          options[:table] = validate_table!(options[:table]) if options.key?(:table)

          result = Schema.call(options)
          if result.failure?
            raise ConfigurationError, "invalid mankai-sockets-sql options: #{result.errors.to_h}"
          end

          DEFAULTS.merge(result.to_h).freeze
        end
      end
    end
  end
end
