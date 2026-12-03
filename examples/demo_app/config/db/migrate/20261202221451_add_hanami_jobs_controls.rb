# frozen_string_literal: true

# Adds unique jobs, recorded output, per-job retention, and per-queue cleanup to mankai-jobs-sql.
#
# It is idempotent: columns and indexes that already exist are left alone, so running it twice
# (or having two copies of it) does no harm.
ROM::SQL.migration do
  up do
    table = :jobs_records
    columns = schema(table, reload: true).map(&:first)
    indexes = indexes(table).values.map { _1[:columns] }

    alter_table(table) do
      add_column :unique_key, String, size: 64 unless columns.include?(:unique_key)
      add_column :unique_period, Integer unless columns.include?(:unique_period)
      add_column :preserve_finished, TrueClass unless columns.include?(:preserve_finished)
      add_column :output, String, text: true unless columns.include?(:output)
    end

    alter_table(table) do
      add_index :unique_key, unique: true unless indexes.include?([:unique_key])
      add_index [:queue, :finished_at] unless indexes.include?([:queue, :finished_at])
    end

    # MySQL/MariaDB connected with fractional_seconds=true: give whole-second time columns
    # (from an install made without it) microseconds.
    if database_type == :mysql && supports_timestamp_usecs?
      %i[jobs_records jobs_ready jobs_scheduled jobs_claimed jobs_blocked jobs_failed jobs_processes jobs_semaphores
         jobs_pauses jobs_recurring_tasks jobs_recurring_runs].each do |name|
        schema(name, reload: true).each do |column, info|
          next unless info[:db_type] == "datetime"

          alter_table(name) { set_column_type column, :"datetime(6)", null: info[:allow_null] }
        end
      end
    end
  end

  down do
    table = :jobs_records
    next unless table_exists?(table)

    columns = schema(table, reload: true).map(&:first)
    indexes = indexes(table).values.map { _1[:columns] }

    alter_table(table) do
      drop_index [:queue, :finished_at] if indexes.include?([:queue, :finished_at])
      drop_index :unique_key if indexes.include?([:unique_key])
    end

    alter_table(table) do
      %i[output preserve_finished unique_period unique_key].each { drop_column(_1) if columns.include?(_1) }
    end
    # Time columns keep their microseconds: narrowing them would lose data.
  end
end
