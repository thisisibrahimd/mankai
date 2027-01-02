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

  it "logs the SQLite locking warning via the container logger when registered",
    if: DATABASE_URL.start_with?("sqlite") do
    plain = Sequel.connect(DATABASE_URL)
    logged = []
    logger = Class.new do
      define_method(:tagged) { |*tags, &block| block.call(tags) }
      define_method(:warn) { |msg, **kwargs| logged << [msg, kwargs] }
    end.new

    app = container { |config| config.store = Mankai::Cache::SQL.store(gateway: plain, expiry: :inline) }
    app.register("logger", logger)

    expect { app["cache"] }.not_to output.to_stderr
    expect(logged.length).to eq(1)
    expect(logged.first.first).to include("busy_handler_timeout")
    expect(logged.first.last).to include(:hint)
  ensure
    plain&.disconnect
  end

  it "wires container logger and notifications into background expiry error reporting" do
    require "dry/monitor"
    bus = Dry::Monitor::Notifications.new(:cache_sql_test)
    events = []
    logged = []
    logger = Class.new do
      define_method(:tagged) { |*_tags, &block| block.call }
      define_method(:error) { |msg, **kwargs| logged << [msg, kwargs] }
    end.new

    app = container { |config| config.store = Mankai::Cache::SQL.store(expiry_batch_size: 2) }
    app.register("db.gateway", DB)
    app.register("logger", logger)
    app.register("notifications", bus)

    cache = app["cache"]
    bus.subscribe(:"mankai.cache.sql.error") { |event| events << event.payload }
    allow(cache.store.expiry).to receive(:call).and_raise(StandardError, "expiry boom")

    cache.write("a", "1")
    cache.close

    expect(events.size).to eq(1)
    expect(events.first[:operation]).to eq(:expiry)
    expect(events.first[:error].message).to eq("expiry boom")
    expect(logged.first.first).to eq("cache expiry failed")
    expect(logged.first.last).to include(error: "StandardError", message: "expiry boom")
  end

  it "rejects anything else" do
    app = container { |config| config.store = Mankai::Cache::SQL.store(gateway: Object.new) }
    expect { app["cache"] }.to raise_error(Mankai::Cache::ConfigurationError, /gateway/)
  end

  it "raises ConfigurationError when the configured gateway key is missing or malformed" do
    missing = container { |config| config.store = Mankai::Cache::SQL.store(gateway: "db.gateways.missing") }
    expect { missing["cache"] }.to raise_error(Mankai::Cache::ConfigurationError, /not registered/)

    blank = container { |config| config.store = Mankai::Cache::SQL.store(gateway: "") }
    expect { blank["cache"] }.to raise_error(Mankai::Cache::ConfigurationError, /gateway/)
  end

  it "registers mankai.cache.sql.error during prepare before start" do
    require "dry/monitor"
    bus = Dry::Monitor::Notifications.new(:cache_sql_prepare_test)
    app = container { |config| config.store = Mankai::Cache::SQL.store }
    app.register("notifications", bus)

    app.prepare(:cache)
    expect { bus.subscribe(:"mankai.cache.sql.error") { nil } }.not_to raise_error
  end
end
