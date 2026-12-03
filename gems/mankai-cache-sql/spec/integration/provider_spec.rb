# frozen_string_literal: true

RSpec.describe "SQL store through the provider" do
  def container(&configure)
    Class.new(Dry::System::Container) do
      register_provider(:cache, from: :mankai_cache) do
        configure(&configure)
      end
    end
  end

  it "resolves the database from a container key" do
    app = container { |config| config.store = Mankai::Cache::SQL.store(max_age: 60) }
    app.register("db.gateway", DB)

    cache = app["cache"]
    expect(cache.store).to be_a(Mankai::Cache::SQL::Store)
    expect(cache.store.expiry.max_age).to eq(60)
    cache.write("a", 1)
    expect(entries.count).to eq(1)
  end

  it "takes a ROM gateway or a Sequel database" do
    gateway = Struct.new(:connection).new(DB)
    expect(container { |config| config.store = Mankai::Cache::SQL.store(gateway: gateway) }["cache"].store.db).to be(DB)
    expect(container { |config| config.store = Mankai::Cache::SQL.store(gateway: DB) }["cache"].store.db).to be(DB)
  end

  it "warns on SQLite unless connections wait for locks without stalling other threads",
    if: DATABASE_URL.start_with?("sqlite") do
    plain = Sequel.connect(DATABASE_URL)
    expect { Mankai::Cache::SQL.database(plain, nil) }.to output(/busy_handler_timeout/).to_stderr
    expect { Mankai::Cache::SQL.database(DB, nil) }.not_to output.to_stderr
  ensure
    plain&.disconnect
  end

  it "rejects anything else" do
    app = container { |config| config.store = Mankai::Cache::SQL.store(gateway: Object.new) }
    expect { app["cache"] }.to raise_error(Mankai::Cache::ConfigurationError, /gateway/)
  end
end
