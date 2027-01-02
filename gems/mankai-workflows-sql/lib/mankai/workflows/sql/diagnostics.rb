# frozen_string_literal: true

module Mankai
  module Workflows
    module SQL
      # Explanations for the error page of Hanami 3.1+ (experimental Hanami diagnostics API).
      # Registered by `lib/mankai/workflows/sql/hanami_diagnostics.rb`, which Hanami loads in
      # development through this gem's `hanami_diagnostics` metadata.
      #
      # @api private
      # @since 0.1.0
      module Diagnostics
        # A query hit a mankai-workflows table or Phase 2 column that does not exist yet.
        #
        # @api private
        # @since 0.1.0
        class MissingTables
          # @api private
          # @since 0.1.0
          TABLE_PATTERNS = [
            /no such table: (?<table>\w*workflow_\w+)/,                         # SQLite
            /relation "(?<table>\w*workflow_\w+)" does not exist/,              # PostgreSQL
            /Table '[^.']*\.?(?<table>\w*workflow_\w+)' doesn't exist/          # MySQL / MariaDB
          ].freeze

          # Phase 2 workflow tables added by the composition upgrade migration.
          #
          # @api private
          # @since 0.1.0
          PHASE2_TABLE_SUFFIXES = %w[workflow_updates workflow_search].freeze

          # Phase 2 columns added by the composition upgrade migration.
          #
          # @api private
          # @since 0.1.0
          PHASE2_COLUMNS = %w[
            memo
            suspended
            token_digest
            heartbeat_at
            heartbeat_details
            cancel_requested
            continuation_count
            child_depth
            parent_workflow_id
            parent_seq
            parent_close_policy
          ].freeze

          # @api private
          # @since 0.1.0
          WORKFLOW_TABLE_REF_PATTERN = /\b\w*workflow_(?:runs|open_runs|activities)\b/i

          # @api private
          # @since 0.1.0
          COLUMN_PATTERNS = [
            /no such column: (?:\w+\.)?(?<column>#{PHASE2_COLUMNS.join("|")})\b/, # SQLite
            /column (?:\w+\.)?"?(?<column>#{PHASE2_COLUMNS.join("|")})"? does not exist/, # PostgreSQL
            /Unknown column '(?:[^.']+\.)?(?<column>#{PHASE2_COLUMNS.join("|")})'/ # MySQL / MariaDB
          ].freeze

          # @api private
          # @since 0.1.0
          def initialize(exception, _context = nil)
            @exception = exception
          end

          # @api private
          # @since 0.1.0
          def applies?
            !table.nil? || !missing_column.nil?
          end

          # @api private
          # @since 0.1.0
          def title
            upgrade_needed? ? "mankai-workflows Phase 2 migration is missing" : "mankai-workflows tables are missing"
          end

          # @api private
          # @since 0.1.0
          def explanation
            if missing_column
              "The column `#{missing_column}` doesn't exist on your mankai-workflows tables. " \
                "Phase 2 composition features require the additive upgrade migration."
            elsif phase2_table?
              "The table `#{table}` doesn't exist. Phase 2 composition features require the " \
                "additive upgrade migration to create workflow update and search tables."
            else
              "The table `#{table}` doesn't exist. mankai-workflows-sql keeps workflow runs and " \
                "event histories in your database, and its migration hasn't been installed or run yet."
            end
          end

          # @api private
          # @since 0.1.0
          def fix
            {
              name: upgrade_needed? ? "Install and run the Phase 2 upgrade migration" : "Install and run the migration",
              text: "Run `#{install_command}`, then `bundle exec hanami db migrate`."
            }
          end

          # @api private
          # @since 0.1.0
          def run_fix
            [install_command, "bundle exec hanami db migrate"].map { |command|
              output = `#{command} 2>&1`
              raise Mankai::Workflows::Error, "`#{command}` failed:\n#{output}" unless $?.success?

              output
            }.join
          end

          private

          # @api private
          # @since 0.1.0
          def install_command
            upgrade_needed? ? "bundle exec hanami workflows install --upgrade" : "bundle exec hanami workflows install"
          end

          # @api private
          # @since 0.1.0
          def upgrade_needed?
            !missing_column.nil? || phase2_table?
          end

          # @api private
          # @since 0.1.0
          def phase2_table?
            tbl = table
            !tbl.nil? && PHASE2_TABLE_SUFFIXES.any? { |suffix| tbl.end_with?(suffix) }
          end

          # @api private
          # @since 0.1.0
          def messages
            list = []
            error = @exception
            while error
              list << error.message
              error = error.cause
            end
            list
          end

          # @api private
          # @since 0.1.0
          def table
            all_messages = messages
            TABLE_PATTERNS.each do |pattern|
              all_messages.each { |message| (match = pattern.match(message)) and return match[:table] }
            end
            nil
          end

          # @api private
          # @since 0.1.0
          def missing_column
            all_messages = messages
            return nil unless all_messages.any? { |message| WORKFLOW_TABLE_REF_PATTERN.match?(message) }

            COLUMN_PATTERNS.each do |pattern|
              all_messages.each { |message| (match = pattern.match(message)) and return match[:column] }
            end
            nil
          end
        end
      end
    end
  end
end
