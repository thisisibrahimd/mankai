# frozen_string_literal: true

# Tables for mankai-jobs-sql. This migration is yours: adapt it as needed, and add later schema
# changes as regular migrations.
#
# It is idempotent: tables that already exist are left alone, so running it twice (or having two
# copies of it) does no harm. Rolling it back drops the tables, whichever copy is rolled back.
ROM::SQL.migration do
  up do
    create_table? :jobs_records do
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

    create_table? :jobs_ready do
      primary_key :id, type: :Bignum
      foreign_key :job_id, :jobs_records, type: :Bignum, null: false, on_delete: :cascade
      String :queue, null: false
      Integer :priority, null: false, default: 0
      Time :created_at, null: false

      index :job_id, unique: true
      index [:priority, :job_id]
      index [:queue, :priority, :job_id]
    end

    create_table? :jobs_scheduled do
      primary_key :id, type: :Bignum
      foreign_key :job_id, :jobs_records, type: :Bignum, null: false, on_delete: :cascade
      String :queue, null: false
      Integer :priority, null: false, default: 0
      Time :scheduled_at, null: false
      Time :created_at, null: false

      index :job_id, unique: true
      index [:scheduled_at, :priority, :job_id]
    end

    create_table? :jobs_claimed do
      primary_key :id, type: :Bignum
      foreign_key :job_id, :jobs_records, type: :Bignum, null: false, on_delete: :cascade
      Bignum :process_id
      Time :created_at, null: false

      index :job_id, unique: true
      index [:process_id, :job_id]
    end

    create_table? :jobs_blocked do
      primary_key :id, type: :Bignum
      foreign_key :job_id, :jobs_records, type: :Bignum, null: false, on_delete: :cascade
      String :queue, null: false
      Integer :priority, null: false, default: 0
      String :concurrency_key, null: false
      Time :expires_at, null: false
      Time :created_at, null: false

      index :job_id, unique: true
      index [:concurrency_key, :priority, :job_id]
      index [:expires_at, :concurrency_key]
    end

    create_table? :jobs_failed do
      primary_key :id, type: :Bignum
      foreign_key :job_id, :jobs_records, type: :Bignum, null: false, on_delete: :cascade
      String :error, text: true
      Time :created_at, null: false

      index :job_id, unique: true
    end

    create_table? :jobs_processes do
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

    create_table? :jobs_semaphores do
      primary_key :id, type: :Bignum
      String :key, null: false
      Integer :value, null: false, default: 1
      Time :expires_at, null: false
      Time :created_at, null: false
      Time :updated_at, null: false

      index :key, unique: true
      index :expires_at
    end

    create_table? :jobs_pauses do
      primary_key :id, type: :Bignum
      String :queue, null: false
      Time :created_at, null: false

      index :queue, unique: true
    end

    create_table? :jobs_recurring_tasks do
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

    create_table? :jobs_recurring_runs do
      primary_key :id, type: :Bignum
      String :task_key, null: false
      Time :run_at, null: false
      Bignum :job_id
      Time :created_at, null: false

      index [:task_key, :run_at], unique: true
      index :job_id
    end
  end

  down do
    drop_table? :jobs_recurring_runs
    drop_table? :jobs_recurring_tasks
    drop_table? :jobs_pauses
    drop_table? :jobs_semaphores
    drop_table? :jobs_processes
    drop_table? :jobs_failed
    drop_table? :jobs_blocked
    drop_table? :jobs_claimed
    drop_table? :jobs_scheduled
    drop_table? :jobs_ready
    drop_table? :jobs_records
  end
end
