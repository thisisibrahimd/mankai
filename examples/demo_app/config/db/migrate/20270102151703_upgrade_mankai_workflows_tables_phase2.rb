# frozen_string_literal: true

# Additive Phase 2 composition migration for mankai-workflows-sql. This migration is yours: adapt
# it as needed, and add later schema changes as regular migrations.
#
# It is idempotent: tables, columns, and indexes that already exist are left alone, so running it
# twice (or on top of a fresh Phase 2 install) does no harm.
ROM::SQL.migration do
  up do
    run_cols = schema(:workflow_runs, reload: true).to_h
    alter_table(:workflow_runs) do
      add_column :memo, String, text: true unless run_cols.key?(:memo)
      add_column :parent_workflow_id, String, size: 255 unless run_cols.key?(:parent_workflow_id)
      add_column :parent_seq, Integer unless run_cols.key?(:parent_seq)
      add_column :parent_close_policy, String, size: 32 unless run_cols.key?(:parent_close_policy)
      add_column :child_depth, Integer, null: false, default: 0 unless run_cols.key?(:child_depth)
      add_column :continuation_count, Integer, null: false, default: 0 unless run_cols.key?(:continuation_count)
    end
    unless indexes(:workflow_runs).values.any? { |idx| idx[:columns] == [:parent_run_id, :status] }
      alter_table(:workflow_runs) { add_index [:parent_run_id, :status] }
    end

    open_cols = schema(:workflow_open_runs, reload: true).to_h
    unless open_cols.key?(:suspended)
      alter_table(:workflow_open_runs) { add_column :suspended, TrueClass, null: false, default: false }
    end

    act_cols = schema(:workflow_activities, reload: true).to_h
    alter_table(:workflow_activities) do
      add_column :token_digest, String, size: 64 unless act_cols.key?(:token_digest)
      add_column :heartbeat_at, Time unless act_cols.key?(:heartbeat_at)
      add_column :heartbeat_details, String, text: true unless act_cols.key?(:heartbeat_details)
      add_column :cancel_requested, TrueClass, null: false, default: false unless act_cols.key?(:cancel_requested)
    end
    unless indexes(:workflow_activities).values.any? { |idx| idx[:columns] == [:token_digest] }
      alter_table(:workflow_activities) { add_index :token_digest, unique: true }
    end

    create_table?(:workflow_updates) do
      String :run_id, size: 37, null: false
      String :update_id, size: 255, null: false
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

    create_table?(:workflow_search) do
      String :run_id, size: 37, null: false
      String :name, size: 128, null: false
      String :attr_type, size: 16, null: false
      String :string_value, size: 255
      Bignum :integer_value
      Time :time_value
      TrueClass :boolean_value

      primary_key [:run_id, :name]
      index [:name, :string_value, :run_id]
      index [:name, :integer_value, :run_id]
      index [:name, :time_value, :run_id]
      index [:name, :boolean_value, :run_id]
    end

    if database_type == :mysql && respond_to?(:supports_timestamp_usecs?) && supports_timestamp_usecs?
      {
        workflow_activities: [[:heartbeat_at, true]],
        workflow_updates: [[:created_at, false], [:updated_at, false]],
        workflow_search: [[:time_value, true]]
      }.each do |table, columns|
        cols = schema(table, reload: true).to_h
        alter_table(table) do
          columns.each do |name, nullable|
            next unless cols[name] && cols[name][:db_type] == "datetime"

            set_column_type name, :"datetime(6)", null: nullable
          end
        end
      end
    end
  end

  down do
    drop_table?(:workflow_search)
    drop_table?(:workflow_updates)

    if table_exists?(:workflow_activities)
      act_idxs = indexes(:workflow_activities).values.map { |idx| idx[:columns] }
      alter_table(:workflow_activities) { drop_index :token_digest } if act_idxs.include?([:token_digest])

      act_cols = schema(:workflow_activities, reload: true).map(&:first)
      alter_table(:workflow_activities) do
        %i[cancel_requested heartbeat_details heartbeat_at token_digest].each do |col|
          drop_column(col) if act_cols.include?(col)
        end
      end
    end

    if table_exists?(:workflow_open_runs)
      open_cols = schema(:workflow_open_runs, reload: true).map(&:first)
      alter_table(:workflow_open_runs) { drop_column :suspended } if open_cols.include?(:suspended)
    end

    if table_exists?(:workflow_runs)
      run_idxs = indexes(:workflow_runs).values.map { |idx| idx[:columns] }
      if run_idxs.include?([:parent_run_id, :status])
        alter_table(:workflow_runs) { drop_index [:parent_run_id, :status] }
      end

      run_cols = schema(:workflow_runs, reload: true).map(&:first)
      alter_table(:workflow_runs) do
        %i[continuation_count child_depth parent_close_policy parent_seq parent_workflow_id memo].each do |col|
          drop_column(col) if run_cols.include?(col)
        end
      end
    end
  end
end
