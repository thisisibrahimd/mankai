# frozen_string_literal: true

require "erb"
require "fileutils"

module Mankai
  module Jobs
    module SQL
      # Renders mankai-jobs-sql's migrations, and installs them into an app.
      #
      # Migrations are versioned: a newer release adds a migration rather than changing an old
      # one, and `hanami jobs install` writes the ones an app does not have yet.
      #
      # @api public
      # @since 0.1.0
      module Migration
        # @api private
        # @since 0.1.0
        Step = Data.define(:name, :template)

        # @api private
        # @since 0.1.0
        STEPS = [
          Step.new("create_mankai_jobs_tables", "create_jobs_tables.rb.erb"),
          Step.new("add_mankai_jobs_controls", "add_jobs_controls.rb.erb")
        ].freeze

        # @api private
        # @since 0.2.0
        ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze

        module_function

        # @param migration_dsl ["ROM::SQL", "Sequel"] the object whose .migration builds it.
        #   Hanami apps use ROM::SQL; plain Sequel projects use Sequel.
        # @param step [Step] which migration (the first by default)
        #
        # @api public
        # @since 0.1.0
        def render(table_prefix: "jobs_", migration_dsl: "ROM::SQL", step: STEPS.first)
          unless ALLOWED_DSLS.include?(migration_dsl)
            raise ConfigurationError,
              "invalid migration_dsl #{migration_dsl.inspect}; use #{ALLOWED_DSLS.inspect}"
          end

          t = Tables.new(table_prefix)
          ERB.new(File.read(template_path(step)), trim_mode: "-").result(binding)
        end

        # Writes the migrations the app does not have yet into config/db/migrate.
        #
        # @return [Array<String>] paths of all the migrations, existing or new
        #
        # @api public
        # @since 0.1.0
        def install(root:, out: $stdout, table_prefix: "jobs_", now: Time.now.utc)
          Tables.new(table_prefix)
          dir = File.join(root.to_s, "config", "db", "migrate")
          created = []
          paths = STEPS.each_with_index.map do |step, index|
            existing(dir, step, out) || write_step(dir, step, now + index, table_prefix).tap { |path| created << path }
          end

          if created.empty?
            out.puts "Migrations already exist: #{paths.join(", ")}"
          else
            created.each { |path| out.puts "Created #{path}" }
            out.puts "Run `hanami db migrate` to update the tables."
          end
          paths
        end

        # @return [String, nil] the app's copy of a migration, noting duplicate copies
        #
        # @api public
        # @since 0.1.0
        def existing(dir, step, out)
          copies = Dir.glob(File.join(dir, "*_#{step.name}.rb")).sort
          if copies.size > 1
            out.puts "Note: #{step.name} exists #{copies.size} times (#{copies.join(", ")}). " \
              "It is idempotent, so this is harmless, but you can delete all but the first."
          end
          copies.first
        end

        # @api public
        # @since 0.1.0
        def write_step(dir, step, time, table_prefix)
          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{time.strftime("%Y%m%d%H%M%S")}_#{step.name}.rb")
          File.write(path, render(table_prefix: table_prefix, step: step))
          path
        end

        # Applies the migrations directly to a Sequel database. For tests and non-Hanami use.
        #
        # @api public
        # @since 0.1.0
        def apply(db, direction = :up, table_prefix: "jobs_")
          Sequel.extension :migration
          tables = Tables.new(table_prefix)
          migrations = [
            build_create_tables_migration(tables),
            build_add_controls_migration(tables)
          ]
          migrations.reverse! if direction == :down
          migrations.each { |migration| migration.apply(db, direction) }
        end

        # @api public
        # @since 0.1.0
        def template_path(step)
          File.join(__dir__, "templates", step.template)
        end

        # @api private
        # @since 0.2.0
        def build_create_tables_migration(tables)
          Sequel.migration do
            up do
              Migration.create_core_tables(self, tables)
              Migration.create_auxiliary_tables(self, tables)
            end

            down do
              %i[
                recurring_runs recurring_tasks pauses semaphores processes
                failed blocked claimed scheduled ready records
              ].each { |name| drop_table?(tables[name]) }
            end
          end
        end

        # @api private
        # @since 0.2.0
        def create_core_tables(db, tables) # rubocop:disable Metrics/AbcSize
          records_table = tables[:records]
          db.create_table?(records_table) do
            primary_key :id, type: :Bignum
            String :uuid, size: 36, null: false
            String :job, null: false
            String :args, text: true, null: false
            String :queue, null: false
            Integer :priority, null: false, default: 0
            Integer :attempts, null: false, default: 0
            Time :scheduled_at
            Time :enqueued_at, null: false
            Time :finished_at
            String :outcome, size: 16
            String :concurrency_key
            Integer :concurrency_limit
            Integer :concurrency_duration
            String :concurrency_on_conflict, size: 16
            Bignum :semaphore_id
            String :metadata, text: true, null: false, default: "{}"
            Time :created_at, null: false
            Time :updated_at, null: false

            index :uuid, unique: true
            index :finished_at
          end

          db.create_table?(tables[:ready]) do
            primary_key :id, type: :Bignum
            foreign_key :job_id, records_table, type: :Bignum, null: false, on_delete: :cascade
            String :queue, null: false
            Integer :priority, null: false, default: 0
            Time :created_at, null: false

            index :job_id, unique: true
            index [:priority, :job_id]
            index [:queue, :priority, :job_id]
          end

          db.create_table?(tables[:scheduled]) do
            primary_key :id, type: :Bignum
            foreign_key :job_id, records_table, type: :Bignum, null: false, on_delete: :cascade
            String :queue, null: false
            Integer :priority, null: false, default: 0
            Time :scheduled_at, null: false
            Time :created_at, null: false

            index :job_id, unique: true
            index [:scheduled_at, :priority, :job_id]
          end

          db.create_table?(tables[:claimed]) do
            primary_key :id, type: :Bignum
            foreign_key :job_id, records_table, type: :Bignum, null: false, on_delete: :cascade
            Bignum :process_id
            Time :created_at, null: false

            index :job_id, unique: true
            index [:process_id, :job_id]
          end

          db.create_table?(tables[:blocked]) do
            primary_key :id, type: :Bignum
            foreign_key :job_id, records_table, type: :Bignum, null: false, on_delete: :cascade
            String :queue, null: false
            Integer :priority, null: false, default: 0
            String :concurrency_key, null: false
            Time :expires_at, null: false
            Time :created_at, null: false

            index :job_id, unique: true
            index [:concurrency_key, :priority, :job_id]
            index [:expires_at, :concurrency_key]
          end
        end

        # @api private
        # @since 0.2.0
        def create_auxiliary_tables(db, tables) # rubocop:disable Metrics/AbcSize
          records_table = tables[:records]
          db.create_table?(tables[:failed]) do
            primary_key :id, type: :Bignum
            foreign_key :job_id, records_table, type: :Bignum, null: false, on_delete: :cascade
            String :error, text: true
            Time :created_at, null: false

            index :job_id, unique: true
          end

          db.create_table?(tables[:processes]) do
            primary_key :id, type: :Bignum
            String :kind, null: false
            String :name, null: false
            Integer :pid, null: false
            String :hostname
            Bignum :supervisor_id
            String :metadata, text: true
            Time :last_heartbeat_at, null: false
            Time :created_at, null: false

            index :name, unique: true
            index :last_heartbeat_at
            index :supervisor_id
          end

          db.create_table?(tables[:semaphores]) do
            primary_key :id, type: :Bignum
            String :key, null: false
            Integer :value, null: false, default: 1
            Time :expires_at, null: false
            Time :created_at, null: false
            Time :updated_at, null: false

            index :key, unique: true
            index :expires_at
          end

          db.create_table?(tables[:pauses]) do
            primary_key :id, type: :Bignum
            String :queue, null: false
            Time :created_at, null: false

            index :queue, unique: true
          end

          db.create_table?(tables[:recurring_tasks]) do
            primary_key :id, type: :Bignum
            String :key, null: false
            String :job, null: false
            String :schedule, null: false
            String :args, text: true, null: false, default: "{}"
            String :queue
            Integer :priority
            String :description
            Time :created_at, null: false
            Time :updated_at, null: false

            index :key, unique: true
          end

          db.create_table?(tables[:recurring_runs]) do
            primary_key :id, type: :Bignum
            String :task_key, null: false
            Time :run_at, null: false
            Bignum :job_id
            Time :created_at, null: false

            index [:task_key, :run_at], unique: true
            index :job_id
          end
        end

        # @api private
        # @since 0.2.0
        def build_add_controls_migration(tables)
          Sequel.migration do
            up do
              Migration.add_controls_up(self, tables)
            end

            down do
              Migration.add_controls_down(self, tables)
            end
          end
        end

        # @api private
        # @since 0.2.0
        def add_controls_up(db, tables)
          table = tables[:records]
          add_controls_columns(db, table, db.schema(table, reload: true).map(&:first))
          indexes = db.indexes(table).values.map { |index| index[:columns] }

          db.alter_table(table) do
            add_index :unique_key, unique: true unless indexes.include?([:unique_key])
            add_index [:queue, :finished_at] unless indexes.include?([:queue, :finished_at])
          end

          upgrade_mysql_timestamps(db, tables)
        end

        # @api private
        # @since 0.2.0
        def add_controls_columns(db, table, columns)
          db.alter_table(table) do
            add_column :unique_key, String, size: 64 unless columns.include?(:unique_key)
            add_column :unique_period, Integer unless columns.include?(:unique_period)
            add_column :preserve_finished, TrueClass unless columns.include?(:preserve_finished)
            add_column :output, String, text: true unless columns.include?(:output)
          end
        end

        # @api private
        # @since 0.2.0
        def upgrade_mysql_timestamps(db, tables)
          return unless db.database_type == :mysql && db.supports_timestamp_usecs?

          tables.to_h.each_value do |name|
            db.schema(name, reload: true).each do |column, info|
              next unless info[:db_type] == "datetime"

              db.alter_table(name) { set_column_type column, :"datetime(6)", null: info[:allow_null] }
            end
          end
        end

        # @api private
        # @since 0.2.0
        def add_controls_down(db, tables)
          table = tables[:records]
          return unless db.table_exists?(table)

          columns = db.schema(table, reload: true).map(&:first)
          indexes = db.indexes(table).values.map { |index| index[:columns] }

          db.alter_table(table) do
            drop_index [:queue, :finished_at] if indexes.include?([:queue, :finished_at])
            drop_index :unique_key if indexes.include?([:unique_key])
          end

          db.alter_table(table) do
            %i[output preserve_finished unique_period unique_key].each do |column|
              drop_column(column) if columns.include?(column)
            end
          end
        end
      end
    end
  end
end
