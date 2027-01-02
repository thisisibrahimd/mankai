# frozen_string_literal: true

require "tmpdir"

RSpec.describe Mankai::Workflows::SQL::Migration do
  it "validates table_prefix and migration_dsl strictly, rejecting SQL injection and bad encodings" do
    expect { described_class.render(table_prefix: "wf_; DROP TABLE users") }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )
    expect { described_class.render(table_prefix: "1bad_") }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )
    bad_utf8 = (+"wf_\xFF").force_encoding(Encoding::UTF_8)
    expect { described_class.render(table_prefix: bad_utf8) }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )
    utf16 = "wf_".encode(Encoding::UTF_16LE)
    expect { described_class.render(table_prefix: utf16) }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )
    expect { described_class.render(migration_dsl: "ActiveRecord") }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )
  end

  it "renders and installs an idempotent migration with custom table_prefix and applies cleanly on SQLite" do
    Dir.mktmpdir do |dir|
      out = StringIO.new
      path = described_class.install(
        root: dir,
        out: out,
        table_prefix: "wf_",
        migration_dsl: "Sequel",
        now: Time.utc(2026, 6, 1, 12, 0, 0)
      )

      expect(File.exist?(path)).to be(true)
      source = File.read(path)
      expect(source).to include("Sequel.migration do")
      expect(source).to include("create_table?(:wf_runs)")
      expect(source).to include("create_table?(:wf_open_runs)")
      expect(source).to include("create_table?(:wf_events)")
      expect(source).to include("create_table?(:wf_activities)")
      expect(source).to include("create_table?(:wf_timers)")

      # Running install a second time is idempotent and does not write a duplicate
      second_out = StringIO.new
      second_path = described_class.install(root: dir, out: second_out, table_prefix: "wf_")
      expect(second_path).to eq(path)
      expect(second_out.string).to include("already exists")
      expect {
        described_class.install(root: dir, out: second_out, migration_dsl: "ActiveRecord")
      }.to raise_error(Mankai::Workflows::ConfigurationError)

      # Apply the rendered migration directly against a fresh SQLite database
      Sequel.sqlite do |sqlite_db|
        Sequel.extension :migration
        migration = instance_eval(source, path)
        migration.apply(sqlite_db, :up)
        # Idempotent re-apply succeeds
        migration.apply(sqlite_db, :up)

        %i[wf_runs wf_open_runs wf_events wf_activities wf_timers wf_updates wf_search].each do |tbl|
          expect(sqlite_db.table_exists?(tbl)).to be(true)
        end

        migration.apply(sqlite_db, :down)
        expect(sqlite_db.table_exists?(:wf_runs)).to be(false)
      end
    end
  end

  it "applies up and down directly via Migration.apply without eval" do
    Sequel.sqlite do |sqlite_db|
      described_class.apply(sqlite_db, :up, table_prefix: "custom_")
      %i[custom_runs custom_open_runs custom_events custom_activities custom_timers custom_updates custom_search].each do |tbl|
        expect(sqlite_db.table_exists?(tbl)).to be(true)
      end
      described_class.apply(sqlite_db, :down, table_prefix: "custom_")
      expect(sqlite_db.table_exists?(:custom_runs)).to be(false)
    end
  end

  it "renders and installs an idempotent Phase 2 upgrade migration and applies on top of Phase 1 schema" do
    expect { described_class.render_upgrade(table_prefix: "bad;prefix") }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )
    expect { described_class.render_upgrade(migration_dsl: "Invalid") }.to raise_error(
      Mankai::Workflows::ConfigurationError
    )

    Dir.mktmpdir do |dir|
      out = StringIO.new
      path = described_class.install(
        root: dir,
        out: out,
        table_prefix: "upg_",
        migration_dsl: "Sequel",
        now: Time.utc(2027, 1, 2, 12, 0, 0),
        upgrade: true
      )

      expect(File.exist?(path)).to be(true)
      expect(path).to include("upgrade_mankai_workflows_tables_phase2")
      source = File.read(path)
      expect(source).to include("create_table?(:upg_updates)")
      expect(source).to include("create_table?(:upg_search)")
      expect(source).to include("add_index :token_digest, unique: true")

      # Idempotent second install
      second_path = described_class.install(root: dir, out: StringIO.new, table_prefix: "upg_", upgrade: true)
      expect(second_path).to eq(path)

      # Execute the rendered ERB upgrade migration directly on SQLite (up, idempotent up, and full down)
      Sequel.sqlite do |sqlite_db|
        Sequel.extension :migration
        described_class.apply_phase1(sqlite_db, :up, table_prefix: "upg_")
        rendered_migration = instance_eval(source, path)
        rendered_migration.apply(sqlite_db, :up)
        rendered_migration.apply(sqlite_db, :up)
        expect(sqlite_db.table_exists?(:upg_updates)).to be(true)
        expect(sqlite_db.table_exists?(:upg_search)).to be(true)
        expect(sqlite_db.schema(:upg_runs, reload: true).to_h.keys).to include(:memo, :continuation_count)
        expect(sqlite_db.schema(:upg_open_runs, reload: true).to_h.keys).to include(:suspended)
        expect(sqlite_db.schema(:upg_activities, reload: true).to_h.keys).to include(:token_digest, :heartbeat_at)

        rendered_migration.apply(sqlite_db, :down)
        expect(sqlite_db.table_exists?(:upg_updates)).to be(false)
        expect(sqlite_db.table_exists?(:upg_search)).to be(false)
        expect(sqlite_db.schema(:upg_runs, reload: true).to_h.keys).not_to include(
          :memo, :parent_workflow_id, :parent_seq, :parent_close_policy, :child_depth, :continuation_count
        )
        expect(sqlite_db.schema(:upg_open_runs, reload: true).to_h.keys).not_to include(:suspended)
        expect(sqlite_db.schema(:upg_activities, reload: true).to_h.keys).not_to include(
          :token_digest, :heartbeat_at, :heartbeat_details, :cancel_requested
        )
      end

      # Apply Phase 1 then Phase 2 upgrade against the configured DB (SQLite/PG/MySQL/MariaDB)
      prefix = "p2upg_"
      tables = Mankai::Workflows::SQL::Tables.new(prefix)
      begin
        described_class.apply_phase1(DB, :up, table_prefix: prefix)
        expect(DB.table_exists?(tables[:updates])).to be(false)
        expect(DB.table_exists?(tables[:search])).to be(false)

        described_class.apply_upgrade(DB, :up, table_prefix: prefix)
        # Re-applying upgrade is idempotent
        described_class.apply_upgrade(DB, :up, table_prefix: prefix)

        expect(DB.table_exists?(tables[:updates])).to be(true)
        expect(DB.table_exists?(tables[:search])).to be(true)
        expect(DB.schema(tables[:runs], reload: true).to_h.keys).to include(:memo, :continuation_count, :child_depth)
        expect(DB.schema(tables[:open_runs], reload: true).to_h.keys).to include(:suspended)
        expect(DB.schema(tables[:activities], reload: true).to_h.keys).to include(
          :token_digest, :heartbeat_at, :heartbeat_details, :cancel_requested
        )
        token_idx = DB.indexes(tables[:activities]).values.find { |idx| idx[:columns] == [:token_digest] }
        expect(token_idx).not_to be_nil
        expect(token_idx[:unique]).to be(true)

        # Rolling back the Phase 2 upgrade removes added tables, indexes, and columns cleanly
        described_class.apply_upgrade(DB, :down, table_prefix: prefix)
        expect(DB.table_exists?(tables[:updates])).to be(false)
        expect(DB.table_exists?(tables[:search])).to be(false)
        expect(DB.schema(tables[:runs], reload: true).to_h.keys).not_to include(
          :memo, :parent_workflow_id, :parent_seq, :parent_close_policy, :child_depth, :continuation_count
        )
        expect(DB.schema(tables[:open_runs], reload: true).to_h.keys).not_to include(:suspended)
        expect(DB.schema(tables[:activities], reload: true).to_h.keys).not_to include(
          :token_digest, :heartbeat_at, :heartbeat_details, :cancel_requested
        )
        expect(DB.indexes(tables[:activities]).values.map { |idx| idx[:columns] }).not_to include([:token_digest])
        expect(DB.indexes(tables[:runs]).values.map { |idx| idx[:columns] }).not_to include([:parent_run_id, :status])
      ensure
        described_class.apply(DB, :down, table_prefix: prefix)
      end
    end
  end
end
