# frozen_string_literal: true

# Tables for mankai-workflows-sql. This migration is yours: adapt it as needed, and add later
# schema changes as regular migrations.
#
# It is idempotent: tables that already exist are left alone, so running it twice (or having two
# copies of it) does no harm. Rolling it back drops the tables, whichever copy is rolled back.
ROM::SQL.migration do
  up do
    create_table?(:workflow_runs) do
      String :run_id, size: 37, primary_key: true
      String :workflow_id, size: 255, null: false
      String :type, size: 255, null: false
      String :status, size: 32, null: false
      String :close_reason, size: 32
      String :queue, size: 255, null: false
      String :input, text: true
      String :result, text: true
      String :error, text: true
      String :parent_run_id, size: 37
      String :continued_from_run_id, size: 37
      Integer :history_length, null: false, default: 0
      Time :execution_deadline
      Time :started_at, null: false
      Time :closed_at
      Time :updated_at, null: false

      index [:workflow_id, :run_id]
      index [:type, :status, :run_id]
      index [:status, :closed_at, :run_id]
    end

    create_table?(:workflow_open_runs) do
      String :workflow_id, size: 255, primary_key: true
      String :run_id, size: 37, null: false

      index :run_id, unique: true
    end

    create_table?(:workflow_events) do
      String :run_id, size: 37, null: false
      Integer :seq, null: false
      String :type, size: 64, null: false
      String :data, text: true, null: false
      Time :recorded_at, null: false

      primary_key [:run_id, :seq]
    end

    create_table?(:workflow_activities) do
      String :run_id, size: 37, null: false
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

    create_table?(:workflow_timers) do
      String :run_id, size: 37, null: false
      Integer :seq, null: false
      Time :fire_at, null: false
      String :status, size: 32, null: false

      primary_key [:run_id, :seq]
      index [:run_id, :status]
    end

    if database_type == :mysql && respond_to?(:supports_timestamp_usecs?) && supports_timestamp_usecs?
      {
        workflow_runs: [[:execution_deadline, true], [:started_at, false], [:closed_at, true], [:updated_at, false]],
        workflow_events: [[:recorded_at, false]],
        workflow_activities: [
          [:first_scheduled_at, false], [:scheduled_at, false], [:started_at, true], [:closed_at, true]
        ],
        workflow_timers: [[:fire_at, false]]
      }.each do |table, columns|
        cols = schema(table).to_h
        alter_table(table) do
          columns.each do |name, nullable|
            next unless cols[name] && cols[name][:db_type] == "datetime"

            set_column_type name, "datetime(6)", null: nullable
          end
        end
      end
    end
  end

  down do
    drop_table?(:workflow_timers)
    drop_table?(:workflow_activities)
    drop_table?(:workflow_events)
    drop_table?(:workflow_open_runs)
    drop_table?(:workflow_runs)
  end
end
