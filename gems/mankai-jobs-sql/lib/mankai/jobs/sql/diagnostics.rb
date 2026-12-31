# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Explanations for the error page of Hanami 3.1+ (experimental Hanami diagnostics API).
      # Registered by `lib/mankai/jobs/sql/hanami_diagnostics.rb`, which Hanami loads in
      # development through this gem's `hanami_diagnostics` metadata.
      #
      # @api private
      # @since 0.1.0
      module Diagnostics
        # A query hit a mankai-jobs table that does not exist yet.
        #
        # @api private
        # @since 0.1.0
        class MissingTables
          # @api private
          # @since 0.1.0
          PATTERNS = [
            /no such table: (?<table>\w*jobs_\w+)/,                          # SQLite
            /relation "(?<table>\w*jobs_\w+)" does not exist/,               # PostgreSQL
            /Table '[^.']*\.?(?<table>\w*jobs_\w+)' doesn't exist/           # MySQL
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
            "mankai-jobs tables are missing"
          end

          # @api private
          # @since 0.1.0
          def explanation
            "The table `#{table}` doesn't exist. mankai-jobs-sql keeps jobs in your database, and its " \
              "migration hasn't been installed or run yet."
          end

          # @api private
          # @since 0.1.0
          def fix
            {
              name: "Install and run the migration",
              text: "Run `bundle exec hanami jobs install`, then `bundle exec hanami db migrate`."
            }
          end

          # @api private
          # @since 0.1.0
          def run_fix
            ["bundle exec hanami jobs install", "bundle exec hanami db migrate"].map { |command|
              output = `#{command} 2>&1`
              raise Mankai::Jobs::Error, "`#{command}` failed:\n#{output}" unless $?.success?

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
