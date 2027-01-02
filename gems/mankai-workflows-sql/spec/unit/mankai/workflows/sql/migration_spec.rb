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

        %i[wf_runs wf_open_runs wf_events wf_activities wf_timers].each do |tbl|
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
      %i[custom_runs custom_open_runs custom_events custom_activities custom_timers].each do |tbl|
        expect(sqlite_db.table_exists?(tbl)).to be(true)
      end
      described_class.apply(sqlite_db, :down, table_prefix: "custom_")
      expect(sqlite_db.table_exists?(:custom_runs)).to be(false)
    end
  end
end
