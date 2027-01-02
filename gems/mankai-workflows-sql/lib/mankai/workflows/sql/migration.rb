# frozen_string_literal: true

require "erb"
require "fileutils"

module Mankai
  module Workflows
    module SQL
      # Renders, installs, and applies the SQL migrations for `mankai-workflows-sql`.
      #
      # `apply`, `apply_phase1`, and `apply_upgrade` build their Sequel migrations directly in
      # Ruby with zero `eval`.
      #
      # @api public
      # @since 0.1.0
      module Migration
        # @api private
        # @since 0.1.0
        STEP_NAME = "create_mankai_workflows_tables"

        # @api private
        # @since 0.1.0
        UPGRADE_STEP_NAME = "upgrade_mankai_workflows_tables_phase2"

        # @api private
        # @since 0.1.0
        TEMPLATE = "create_workflows_tables.rb.erb"

        # @api private
        # @since 0.1.0
        UPGRADE_TEMPLATE = "upgrade_workflows_tables_phase2.rb.erb"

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
          ERB.new(File.read(template_path(TEMPLATE)), trim_mode: "-").result(binding)
        end

        # Renders the additive, editable, idempotent Phase 2 upgrade migration source.
        #
        # @param table_prefix [String]
        # @param migration_dsl [String] `"ROM::SQL"` or `"Sequel"`
        # @return [String]
        # @raise [Mankai::Workflows::ConfigurationError]
        #
        # @api public
        # @since 0.1.0
        def render_upgrade(table_prefix: Tables::DEFAULT_PREFIX, migration_dsl: "ROM::SQL")
          validate_migration_dsl!(migration_dsl)

          t = Tables.new(table_prefix)
          ERB.new(File.read(template_path(UPGRADE_TEMPLATE)), trim_mode: "-").result(binding)
        end

        # Writes the workflow tables migration (or additive Phase 2 upgrade migration when
        # `upgrade: true`) into `config/db/migrate` if not already present.
        #
        # @param root [String, Pathname]
        # @param out [#puts]
        # @param table_prefix [String]
        # @param migration_dsl [String]
        # @param now [Time]
        # @param upgrade [Boolean]
        # @return [String] path of the existing or newly written migration
        #
        # @api public
        # @since 0.1.0
        def install(
          root:,
          out: $stdout,
          table_prefix: Tables::DEFAULT_PREFIX,
          migration_dsl: "ROM::SQL",
          now: Time.now.utc,
          upgrade: false
        )
          if upgrade
            return install_upgrade(
              root: root, out: out, table_prefix: table_prefix, migration_dsl: migration_dsl, now: now
            )
          end

          install_migration(
            root: root, out: out, table_prefix: table_prefix, migration_dsl: migration_dsl,
            now: now, step_name: STEP_NAME, source: render(table_prefix: table_prefix, migration_dsl: migration_dsl),
            next_step: "Run `bundle exec hanami db migrate` to create the workflow tables."
          )
        end

        # Writes the additive Phase 2 upgrade migration into `config/db/migrate` if not present.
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
        def install_upgrade(
          root:,
          out: $stdout,
          table_prefix: Tables::DEFAULT_PREFIX,
          migration_dsl: "ROM::SQL",
          now: Time.now.utc
        )
          install_migration(
            root: root, out: out, table_prefix: table_prefix, migration_dsl: migration_dsl,
            now: now, step_name: UPGRADE_STEP_NAME,
            source: render_upgrade(table_prefix: table_prefix, migration_dsl: migration_dsl),
            next_step: "Run `bundle exec hanami db migrate` to apply the Phase 2 workflow tables and columns."
          )
        end

        # @api private
        # @since 0.1.0
        def validate_migration_dsl!(migration_dsl)
          return if ALLOWED_DSLS.include?(migration_dsl)

          raise ConfigurationError,
            "Invalid migration_dsl #{migration_dsl.inspect}; expected one of #{ALLOWED_DSLS.inspect}"
        end

        # Applies the full workflow tables migration (Phase 1 + Phase 2) directly without `eval`.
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
          if direction == :up
            build_phase1_migration(tables).apply(db, :up)
            build_upgrade_migration(tables).apply(db, :up)
            upgrade_mysql_timestamps(db, tables)
          else
            build_upgrade_migration(tables).apply(db, :down)
            build_phase1_migration(tables).apply(db, :down)
          end
        end

        # Applies only the Phase 1 workflow tables schema (for upgrade testing).
        #
        # @param db [Sequel::Database]
        # @param direction [Symbol] `:up` or `:down`
        # @param table_prefix [String]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def apply_phase1(db, direction = :up, table_prefix: Tables::DEFAULT_PREFIX)
          Sequel.extension :migration
          tables = Tables.new(table_prefix)
          build_phase1_migration(tables).apply(db, direction)
          if direction == :up
            upgrade_mysql_timestamps_for(db, %i[runs open_runs events activities timers].map { |name| tables[name] })
          end
        end

        # Applies the additive Phase 2 upgrade migration directly without `eval`.
        #
        # @param db [Sequel::Database]
        # @param direction [Symbol] `:up` or `:down`
        # @param table_prefix [String]
        # @return [void]
        #
        # @api public
        # @since 0.1.0
        def apply_upgrade(db, direction = :up, table_prefix: Tables::DEFAULT_PREFIX)
          Sequel.extension :migration
          tables = Tables.new(table_prefix)
          build_upgrade_migration(tables).apply(db, direction)
          upgrade_mysql_timestamps(db, tables) if direction == :up
        end

        # @api private
        # @since 0.1.0
        def install_migration(root:, out:, table_prefix:, migration_dsl:, now:, step_name:, source:, next_step:)
          validate_migration_dsl!(migration_dsl)
          Tables.new(table_prefix)
          dir = File.join(root.to_s, "config", "db", "migrate")
          existing_path = existing(dir, out, step_name: step_name)
          if existing_path
            out.puts "Migration already exists: #{existing_path}"
            return existing_path
          end

          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{now.getutc.strftime("%Y%m%d%H%M%S")}_#{step_name}.rb")
          File.write(path, source)
          out.puts "Created #{path}"
          out.puts next_step
          path
        end

        # @api private
        # @since 0.1.0
        def template_path(filename = TEMPLATE)
          File.join(__dir__, "templates", filename)
        end

        # @api private
        # @since 0.1.0
        def existing(dir, out, step_name: STEP_NAME)
          copies = Dir.glob(File.join(dir, "*_#{step_name}.rb")).sort
          if copies.size > 1
            out.puts "Note: #{step_name} exists #{copies.size} times (#{copies.join(", ")}). " \
              "It is idempotent, so this is harmless, but you can delete all but the first."
          end
          copies.first
        end

        # @api private
        # @since 0.1.0
        def build_phase1_migration(tables)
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
        def build_upgrade_migration(tables)
          Sequel.migration do
            up do
              Migration.alter_runs_table_phase2(self, tables)
              Migration.alter_open_runs_table_phase2(self, tables)
              Migration.alter_activities_table_phase2(self, tables)
              Migration.create_updates_table(self, tables)
              Migration.create_search_table(self, tables)
            end

            down do
              %i[search updates].each { |name| drop_table?(tables[name]) }
              Migration.revert_activities_table_phase2(self, tables)
              Migration.revert_open_runs_table_phase2(self, tables)
              Migration.revert_runs_table_phase2(self, tables)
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

        # @api private
        # @since 0.1.0
        def alter_runs_table_phase2(db, tables)
          table = tables[:runs]
          cols = db.schema(table, reload: true).to_h
          missing = phase2_run_columns.reject { |name, *| cols.key?(name) }
          unless missing.empty?
            db.alter_table(table) do
              missing.each { |name, type, opts| add_column(name, type, **opts) }
            end
          end

          return if db.indexes(table).values.any? { |idx| idx[:columns] == [:parent_run_id, :status] }

          db.alter_table(table) { add_index [:parent_run_id, :status] }
        end

        # @api private
        # @since 0.1.0
        def phase2_run_columns
          wf_id_len = IDs::MAX_WORKFLOW_ID_LENGTH
          [
            [:memo, String, {text: true}],
            [:parent_workflow_id, String, {size: wf_id_len}],
            [:parent_seq, Integer, {}],
            [:parent_close_policy, String, {size: 32}],
            [:child_depth, Integer, {null: false, default: 0}],
            [:continuation_count, Integer, {null: false, default: 0}]
          ]
        end

        # @api private
        # @since 0.1.0
        def alter_open_runs_table_phase2(db, tables)
          table = tables[:open_runs]
          cols = db.schema(table, reload: true).to_h
          return if cols.key?(:suspended)

          db.alter_table(table) { add_column :suspended, TrueClass, null: false, default: false }
        end

        # @api private
        # @since 0.1.0
        def alter_activities_table_phase2(db, tables)
          table = tables[:activities]
          cols = db.schema(table, reload: true).to_h

          db.alter_table(table) do
            add_column :token_digest, String, size: 64 unless cols.key?(:token_digest)
            add_column :heartbeat_at, Time unless cols.key?(:heartbeat_at)
            add_column :heartbeat_details, String, text: true unless cols.key?(:heartbeat_details)
            add_column :cancel_requested, TrueClass, null: false, default: false unless cols.key?(:cancel_requested)
          end

          return if db.indexes(table).values.any? { |idx| idx[:columns] == [:token_digest] }

          db.alter_table(table) { add_index :token_digest, unique: true }
        end

        # @api private
        # @since 0.1.0
        def revert_runs_table_phase2(db, tables)
          table = tables[:runs]
          return unless db.table_exists?(table)

          if db.indexes(table).values.any? { |idx| idx[:columns] == [:parent_run_id, :status] }
            db.alter_table(table) { drop_index [:parent_run_id, :status] }
          end
          drop_existing_columns(
            db, table, %i[continuation_count child_depth parent_close_policy parent_seq parent_workflow_id memo]
          )
        end

        # @api private
        # @since 0.1.0
        def revert_open_runs_table_phase2(db, tables)
          table = tables[:open_runs]
          return unless db.table_exists?(table)

          drop_existing_columns(db, table, %i[suspended])
        end

        # @api private
        # @since 0.1.0
        def revert_activities_table_phase2(db, tables)
          table = tables[:activities]
          return unless db.table_exists?(table)

          if db.indexes(table).values.any? { |idx| idx[:columns] == [:token_digest] }
            db.alter_table(table) { drop_index :token_digest }
          end
          drop_existing_columns(db, table, %i[cancel_requested heartbeat_details heartbeat_at token_digest])
        end

        # @api private
        # @since 0.1.0
        def drop_existing_columns(db, table, column_names)
          existing = db.schema(table, reload: true).map(&:first)
          to_drop = column_names.select { |col| existing.include?(col) }
          return if to_drop.empty?

          db.alter_table(table) { to_drop.each { |col| drop_column(col) } }
        end

        # @api private
        # @since 0.1.0
        def create_updates_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH
          upd_id_len = IDs::MAX_UPDATE_ID_LENGTH

          db.create_table?(tables[:updates]) do
            String :run_id, size: run_id_len, null: false
            String :update_id, size: upd_id_len, null: false
            String :name, size: 255, null: false
            String :status, size: 32, null: false
            String :request_digest, size: 64, null: false
            String :data, text: true
            String :reply, text: true
            Time :created_at, null: false
            Time :updated_at, null: false

            primary_key [:run_id, :update_id]
            index :update_id
          end
        end

        # @api private
        # @since 0.1.0
        def create_search_table(db, tables)
          run_id_len = IDs::RUN_ID_COLUMN_LENGTH
          name_len = SearchAttributes::MAX_NAME_LENGTH
          str_len = SearchAttributes::MAX_STRING_BYTES

          db.create_table?(tables[:search]) do
            String :run_id, size: run_id_len, null: false
            String :name, size: name_len, null: false
            String :attr_type, size: 16, null: false
            String :string_value, size: str_len
            Bignum :integer_value
            Time :time_value
            TrueClass :boolean_value

            primary_key [:run_id, :name]
            index [:name, :string_value, :run_id]
            index [:name, :integer_value, :run_id]
            index [:name, :time_value, :run_id]
            index [:name, :boolean_value, :run_id]
          end
        end

        # Upgrades MySQL/MariaDB `datetime` columns to `datetime(6)` for microsecond precision.
        #
        # @api private
        # @since 0.1.0
        def upgrade_mysql_timestamps(db, tables)
          upgrade_mysql_timestamps_for(db, tables.to_h.values)
        end

        # @api private
        # @since 0.1.0
        def upgrade_mysql_timestamps_for(db, table_names)
          return unless db.database_type == :mysql && db.supports_timestamp_usecs?

          table_names.each do |name|
            next unless db.table_exists?(name)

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
