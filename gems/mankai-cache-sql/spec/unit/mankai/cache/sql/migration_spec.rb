# frozen_string_literal: true

require "stringio"
require "tmpdir"

RSpec.describe Mankai::Cache::SQL::Migration do
  it "renders for ROM by default, with the table name" do
    source = described_class.render(table: :app_cache)
    expect(source).to include("ROM::SQL.migration do")
    expect(source).to include("create_table? :app_cache")
  end

  it "installs the migration once" do
    Dir.mktmpdir do |root|
      out = StringIO.new
      path = described_class.install(root: root, out: out, now: Time.utc(2026, 1, 2, 3, 4, 5))
      expect(path).to end_with("config/db/migrate/20260102030405_create_mankai_cache_entries.rb")
      expect(described_class.install(root: root, out: out)).to eq(path)
      expect(out.string).to include("Created", "already exists")
    end
  end

  it "installs into a gateway's migrations directory" do
    Dir.mktmpdir do |root|
      out = StringIO.new
      path = described_class.install(root: root, out: out, gateway: :cache, now: Time.utc(2026, 1, 2, 3, 4, 5))
      expect(path).to end_with("config/db/cache_migrate/20260102030405_create_mankai_cache_entries.rb")
      expect(described_class.install(root: root, out: out, gateway: "default")).to include("config/db/migrate/")
    end
  end

  it "is idempotent" do
    expect { described_class.apply(DB) }.not_to raise_error
    expect(DB.table_exists?(:cache_entries)).to be(true)
  end

  it "rejects unsafe table names in render, install, and apply" do
    bad = :"cache_entries\nKernel.exit!"
    expect { described_class.render(table: bad) }.to raise_error(Mankai::Cache::ConfigurationError, /invalid table/)
    expect { described_class.apply(DB, :up, table: bad) }
      .to raise_error(Mankai::Cache::ConfigurationError, /invalid table/)
    Dir.mktmpdir do |root|
      expect { described_class.install(root: root, table: bad) }
        .to raise_error(Mankai::Cache::ConfigurationError, /invalid table/)
    end
  end

  it "rejects unknown migration_dsl values" do
    expect { described_class.render(migration_dsl: "Kernel.system('id')") }
      .to raise_error(Mankai::Cache::ConfigurationError, /migration_dsl/)
  end
end
