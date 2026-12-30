# frozen_string_literal: true

module Mankai
  module Sockets
    module SQL
      # Explanations for the error page of Hanami 3.1+ (experimental Hanami diagnostics API).
      # Registered by `lib/mankai/sockets/sql/hanami_diagnostics.rb`, which Hanami loads in
      # development through this gem's `hanami_diagnostics` metadata.
      #
      # @api private
      # @since 0.1.0
      module Diagnostics
        # A query hit a mankai-sockets table that does not exist yet.
        #
        # @api private
        # @since 0.1.0
        class MissingTables
          # @api private
          # @since 0.1.0
          PATTERNS = [
            /no such table: (?<table>\w*sockets_\w+)/,
            /relation "(?<table>\w*sockets_\w+)" does not exist/,
            /Table '[^.']*\.?(?<table>\w*sockets_\w+)' doesn't exist/
          ].freeze

          # @api private
          # @since 0.1.0
          def initialize(exception, _context = nil)
            @exception = exception
          end

          # @api private
          # @since 0.1.0
          def applies?
            !table.nil?
          end

          # @api private
          # @since 0.1.0
          def title
            "mankai-sockets tables are missing"
          end

          # @api private
          # @since 0.1.0
          def explanation
            "The table `#{table}` doesn't exist. mankai-sockets-sql stores broadcasts in your database, " \
              "and its migration hasn't been installed or run yet."
          end

          # @api private
          # @since 0.1.0
          def fix
            {
              name: "Install and run the migration",
              text: "Run `bundle exec hanami sockets install`, then `bundle exec hanami db migrate`."
            }
          end

          # @api private
          # @since 0.1.0
          def run_fix
            ["bundle exec hanami sockets install", "bundle exec hanami db migrate"].map { |command|
              output = `#{command} 2>&1`
              raise Sockets::Error, "`#{command}` failed:\n#{output}" unless $?.success?

              output
            }.join
          end

          private

          # @api private
          # @since 0.1.0
          def table
            messages = []
            error = @exception
            while error
              messages << error.message
              error = error.cause
            end
            PATTERNS.each do |pattern|
              messages.each { |message| (match = pattern.match(message)) and return match[:table] }
            end
            nil
          end
        end
      end
    end
  end
end
