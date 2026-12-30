# frozen_string_literal: true

require "tmpdir"

RSpec.describe Mankai::Sockets::SQL::Migration do
  it "renders both migration DSLs" do
    expect(described_class.render(migration_dsl: "ROM::SQL")).to include("ROM::SQL.migration")
    expect(described_class.render(migration_dsl: "Sequel")).to include("Sequel.migration")
  end

  it "installs once" do
    Dir.mktmpdir do |dir|
      out = StringIO.new
      first = described_class.install(root: dir, out: out)
      second = described_class.install(root: dir, out: out)
      expect(first).to eq(second)
      expect(File.read(first)).to include("create_table? :sockets_messages")
      expect(out.string).to include("already exists")
    end
  end

  it "applies idempotently" do
    expect { described_class.apply(DB) }.not_to raise_error
  end

  it "installs into a named gateway directory when gateway is given" do
    Dir.mktmpdir do |dir|
      out = StringIO.new
      path = described_class.install(root: dir, out: out, gateway: :sockets)
      expect(path).to include("config/db/sockets_migrate/")
      expect(File.exist?(path)).to be(true)
    end
  end

  it "rejects invalid table identifiers without executing code" do
    executed = false
    bad_tables = [
      :"sockets_messages.tap { executed = true }",
      "sockets; DROP TABLE users",
      "123_invalid",
      "UpperCase",
      ""
    ]

    bad_tables.each do |bad|
      expect { described_class.render(table: bad) }.to raise_error(Mankai::Sockets::ConfigurationError)
      expect { described_class.apply(DB, :up, table: bad) }.to raise_error(Mankai::Sockets::ConfigurationError)
    end
    expect(executed).to be(false)
  end
end
