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

  it "rejects unknown migration_dsl values" do
    evil_subclass = Class.new(String) { def to_s = "Kernel.exit!" }.new("ROM::SQL")
    ["Kernel.system('id')", "ROM::SQL\nKernel.exit!", :Sequel, nil, "", evil_subclass].each do |bad_dsl|
      expect { described_class.render(migration_dsl: bad_dsl) }
        .to raise_error(Mankai::Sockets::ConfigurationError, /migration_dsl/)
    end
  end

  it "rejects invalid and path-traversal gateway names without creating files" do
    Dir.mktmpdir do |root|
      [
        "../../../escaped",
        "../sockets",
        "sockets/nested",
        "sockets\\nested",
        "sockets\0",
        "sockets\n",
        "sockets".encode("UTF-16BE"),
        "Upper",
        "123bad",
        "",
        :"",
        :"../bad",
        123,
        false,
        "bad\xff".dup.force_encoding("UTF-8")
      ].each do |bad|
        expect { described_class.install(root: root, out: StringIO.new, gateway: bad) }
          .to raise_error(Mankai::Sockets::ConfigurationError, /invalid gateway/)
      end
      expect(Dir.children(root)).to be_empty
    end
  end

  it "detects existing migrations when root contains Dir.glob metacharacters" do
    Dir.mktmpdir("mankai[sockets]*?") do |root|
      out = StringIO.new
      first = described_class.install(root: root, out: out, now: Time.utc(2026, 1, 2, 3, 4, 5))
      second = described_class.install(root: root, out: out, now: Time.utc(2026, 1, 2, 3, 4, 6))
      expect(second).to eq(first)
      expect(out.string).to include("already exists")
    end
  end
end
