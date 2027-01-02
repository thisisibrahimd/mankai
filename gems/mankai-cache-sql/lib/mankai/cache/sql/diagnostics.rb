# frozen_string_literal: true

module Mankai
  class Cache
    module SQL
      # Explanations for the error page of Hanami 3.1+ (experimental Hanami diagnostics API).
      # Registered by `lib/mankai/cache/sql/hanami_diagnostics.rb`, which Hanami loads in
      # development through this gem's `hanami_diagnostics` metadata.
      #
      # @api private
      # @since 0.2.0
      module Diagnostics
        # A query hit a mankai-cache-sql table that does not exist yet.
        #
        # @api private
        # @since 0.2.0
        class MissingTables
          # @api private
          # @since 0.2.0
          PATTERNS = [
            /no such table: (?<table>\w*cache_entries\w*)/,
            /relation "(?<table>\w*cache_entries\w*)" does not exist/,
            /Table '[^.']*\.?(?<table>\w*cache_entries\w*)' doesn't exist/
          ].freeze

          # @api private
          # @since 0.2.0
          def initialize(exception, _context = nil)
            @exception = exception
          end

          # @api private
          # @since 0.2.0
          def applies?
            !table.to_s.empty?
          end

          # @api private
          # @since 0.2.0
          def title
            "mankai-cache table is missing"
          end

          # @api private
          # @since 0.2.0
          def explanation
            "The table `#{table}` doesn't exist. mankai-cache-sql keeps cache entries in your database, " \
              "and its migration hasn't been installed or run yet."
          end

          # @api private
          # @since 0.2.0
          def fix
            {
              name: "Install and run the migration",
              text: "Run `bundle exec ruby -rmankai/cache/sql -e " \
                    "'Mankai::Cache::SQL::Migration.install(root: Dir.pwd)'`, " \
                    "then `bundle exec hanami db migrate`."
            }
          end

          # @api private
          # @since 0.2.0
          def run_fix
            commands = [
              "bundle exec ruby -rmankai/cache/sql -e 'Mankai::Cache::SQL::Migration.install(root: Dir.pwd)'",
              "bundle exec hanami db migrate"
            ]
            commands.map { |command|
              output = `#{command} 2>&1`
              raise Cache::Error, "`#{command}` failed:\n#{output}" unless $?.success?

              output
            }.join
          end

          # @api private
          # @since 0.2.0
          # :reek:ManualDispatch
          def self.collect_messages(error)
            messages = []
            seen = {}.compare_by_identity
            while error && !seen[error]
              seen[error] = true
              messages << normalize_message(error.message)
              error = error.respond_to?(:cause) ? error.cause : nil
            end
            messages
          end

          # @api private
          # @since 0.2.0
          def self.normalize_message(message)
            text = message.to_s
            text = text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) unless text.encoding == Encoding::UTF_8
            text.valid_encoding? ? text : text.scrub
          end

          # @api private
          # @since 0.2.0
          def self.match_table(message)
            PATTERNS.each do |pattern|
              match = pattern.match(message)
              return match[:table] if match
            end
            nil
          end

          private

          # @api private
          # @since 0.2.0
          def table
            self.class.collect_messages(@exception).each do |message|
              matched = self.class.match_table(message)
              return matched if matched
            end
            nil
          end
        end
      end
    end
  end
end
