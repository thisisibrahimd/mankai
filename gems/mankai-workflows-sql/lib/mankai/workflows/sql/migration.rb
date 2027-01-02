# frozen_string_literal: true

require "erb"
require "fileutils"

module Mankai
  module Workflows
    module SQL
      # Renders, installs, and applies the SQL migrations for `mankai-workflows-sql`.
      #
      # `apply` builds its Sequel migration directly in Ruby with zero `eval`.
      #
      # @api public
      # @since 0.1.0
      module Migration
        # @api private
        # @since 0.1.0
        STEP_NAME = "create_mankai_workflows_tables"

        # @api private
        # @since 0.1.0
        TEMPLATE = "create_workflows_tables.rb.erb"

        # Allowed migration DSL prefixes.
        #
        # @api private
        # @since 0.1.0
        ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze

        module_function

        # Renders the editable, idempotent migration source.
        #
        # @param table_prefix [String]
        # @param migration_dsl [String] `"ROM::SQL"` or `"Sequel"`
        # @return [String]
        # @raise [Mankai::Workflows::ConfigurationError]
        #
        # @api public
        # @since 0.1.0
        def render(table_prefix: Tables::DEFAULT_PREFIX, migration_dsl: "ROM::SQL")
          validate_migration_dsl!(migration_dsl)

          t = Tables.new(table_prefix)
          ERB.new(File.read(template_path), trim_mode: "-").result(binding)
        end

        # Writes the workflow tables migration into `config/db/migrate` if not already present.
        #
        # @param root [String, Pathname]
        # @param out [#puts]
        # @param table_prefix [String]
        # @param migration_dsl [String]
        # @param now [Time]
        # @return [String] path of the existing or newly written migration
        #
        # @api public
        # @since 0.1.0
        def install(
          root:,
          out: $stdout,
          table_prefix: Tables::DEFAULT_PREFIX,
          migration_dsl: "ROM::SQL",
          now: Time.now.utc
        )
          validate_migration_dsl!(migration_dsl)
          Tables.new(table_prefix)
          dir = File.join(root.to_s, "config", "db", "migrate")
          existing_path = existing(dir, out)
          if existing_path
            out.puts "Migration already exists: #{existing_path}"
            return existing_path
          end

          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{now.getutc.strftime("%Y%m%d%H%M%S")}_#{STEP_NAME}.rb")
          File.write(path, render(table_prefix: table_prefix, migration_dsl: migration_dsl))
          out.puts "Created #{path}"
          out.puts "Run `bundle exec hanami db migrate` to create the workflow tables."
          path
        end

        # @api private
        # @since 0.1.0
        def validate_migration_dsl!(migration_dsl)
          return if ALLOWED_DSLS.include?(migration_dsl)

          raise ConfigurationError,
            "Invalid migration_dsl #{migration_dsl.inspect}; expected one of #{ALLOWED_DSLS.inspect}"
        end

        # Applies the workflow tables migration directly to a Sequel database without `eval`.
        #
        # @param db [Sequel::Database]
        # @param direction [Symbol] `:up` or `:down`
        # @param table_prefix [String]
        # @return [void]
        #
        # @api public
        # @since 0.1.0
        def apply(db, direction = :up, table_prefix: Tables::DEFAULT_PREFIX)
          Sequel.extension :migration
          tables = Tables.new(table_prefix)
          build_migration(tables).apply(db, direction)
          upgrade_mysql_timestamps(db, tables) if direction == :up
        end

        # @api private
        # @since 0.1.0
        def template_path
          File.join(__dir__, "templates", TEMPLATE)
        end

        # @api private
        # @since 0.1.0
        def existing(dir, out)
          copies = Dir.glob(File.join(dir, "*_#{STEP_NAME}.rb")).sort
          if copies.size > 1
            out.puts "Note: #{STEP_NAME} exists #{copies.size} times (#{copies.join(", ")}). " \
              "It is idempotent, so this is harmless, but you can delete all but the first."
          end
          copies.first
        end

        # @api private
        # @since 0.1.0
        def build_migration(tables)
          Sequel.migration do
            up do
              Migration.create_runs_table(self, tables)
              Migration.create_open_runs_table(self, tables)
              Migration.create_events_table(self, tables)
              Migration.create_activities_table(self, tables)
              Migration.create_timers_table(self, tables)
            end

            down do
              %i[timers activities events open_runs runs].each { |name| drop_table?(tables[name]) }
            end
          end
        end

        # @api private
        # @since 0.1.0
        def create_runs_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH
          wf_id_len = IDs::MAX_WORKFLOW_ID_LENGTH

          db.create_table?(tables[:runs]) do
            String :run_id, size: run_id_len, primary_key: true
            String :workflow_id, size: wf_id_len, null: false
            String :type, size: 255, null: false
            String :status, size: 32, null: false
            String :close_reason, size: 32
            String :queue, size: 255, null: false
            String :input, text: true
            String :result, text: true
            String :error, text: true
            String :parent_run_id, size: run_id_len
            String :continued_from_run_id, size: run_id_len
            Integer :history_length, null: false, default: 0
            Time :execution_deadline
            Time :started_at, null: false
            Time :closed_at
            Time :updated_at, null: false

            index [:workflow_id, :run_id]
            index [:type, :status, :run_id]
            index [:status, :closed_at, :run_id]
          end
        end

        # @api private
        # @since 0.1.0
        def create_open_runs_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH
          wf_id_len = IDs::MAX_WORKFLOW_ID_LENGTH

          db.create_table?(tables[:open_runs]) do
            String :workflow_id, size: wf_id_len, primary_key: true
            String :run_id, size: run_id_len, null: false

            index :run_id, unique: true
          end
        end

        # @api private
        # @since 0.1.0
        def create_events_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH

          db.create_table?(tables[:events]) do
            String :run_id, size: run_id_len, null: false
            Integer :seq, null: false
            String :type, size: 64, null: false
            String :data, text: true, null: false
            Time :recorded_at, null: false

            primary_key [:run_id, :seq]
          end
        end

        # @api private
        # @since 0.1.0
        def create_activities_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH

          db.create_table?(tables[:activities]) do
            String :run_id, size: run_id_len, null: false
            Integer :seq, null: false
            String :key, size: 255, null: false
            String :queue, size: 255, null: false
            String :status, size: 32, null: false
            Integer :attempt, null: false, default: 1
            String :retry_policy, text: true, null: false
            String :timeouts, text: true, null: false
            Time :first_scheduled_at, null: false
            Time :scheduled_at, null: false
            Time :started_at
            String :last_error, text: true
            Time :closed_at

            primary_key [:run_id, :seq]
            index [:run_id, :status]
          end
        end

        # @api private
        # @since 0.1.0
        def create_timers_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH

          db.create_table?(tables[:timers]) do
            String :run_id, size: run_id_len, null: false
            Integer :seq, null: false
            Time :fire_at, null: false
            String :status, size: 32, null: false

            primary_key [:run_id, :seq]
            index [:run_id, :status]
          end
        end

        # Upgrades MySQL/MariaDB `datetime` columns to `datetime(6)` for microsecond precision.
        #
        # @api private
        # @since 0.1.0
        def upgrade_mysql_timestamps(db, tables)
          return unless db.database_type == :mysql && db.supports_timestamp_usecs?

          tables.to_h.each_value do |name|
            db.schema(name, reload: true).each do |column, info|
              next unless info[:db_type] == "datetime"

              db.alter_table(name) { set_column_type column, :"datetime(6)", null: info[:allow_null] }
            end
          end
        end
      end
    end
  end
end
