# frozen_string_literal: true

require "tmpdir"
require "dry/monitor"

RSpec.describe Mankai::Cache::ProviderSource do
  def container(&configure)
    Class.new(Dry::System::Container) do
      register_provider(:cache, from: :mankai_cache) do
        configure(&configure) if configure
      end
    end
  end

  it "registers a memory cache by default" do
    cache = container.then { |c| c["cache"] }
    expect(cache).to be_a(Mankai::Cache)
    expect(cache.store).to be_a(Mankai::Cache::Stores::Memory)
    expect(cache.fetch("a") { |_key| 1 }).to eq(1)
  end

  it "builds stores by name, with options" do
    dir = Dir.mktmpdir
    cache = container { |config|
      config.store = :file
      config.store_options = {path: dir}
      config.namespace = "app"
      config.expires_in = 60
      config.serializer = :json
    }["cache"]

    expect(cache.store).to be_a(Mankai::Cache::Stores::File)
    expect(cache.store.path).to eq(dir)
    expect(cache.key_for("a")).to eq("app:a")
    expect(cache.expires_in).to eq(60)
    expect(cache.coder.serializer).to be(Mankai::Cache::Serializers::JSON)
  ensure
    FileUtils.rm_rf(dir)
  end

  it "needs a path for the file store outside a Hanami app" do
    expect { container { |config| config.store = :file }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /path/)
  end

  it "takes a store object or a factory called with the container" do
    store = Mankai::Cache::Stores::Null.new
    expect(container { |config| config.store = store }["cache"].store).to be(store)

    seen = nil
    cache = container { |config|
      config.store = ->(target) {
        seen = target
        store
      }
    }
    expect(cache["cache"].store).to be(store)
    expect(seen).to be(cache)
  end

  it "rejects unknown stores" do
    expect { container { |config| config.store = :redis }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /unknown store :redis/)
  end

  it "publishes events on the container's notifications" do
    app = container
    notifications = Dry::Monitor::Notifications.new(:test)
    app.register("notifications", notifications)
    events = []
    cache = app["cache"]
    notifications.subscribe(:"mankai.cache.read") { |event| events << event.payload }

    cache.read("a")
    expect(events).to contain_exactly(include(key: "a", hit: false))
  end

  it "lets the provider subscribe to events, by Symbol, once it has started" do
    events = []
    app = Class.new(Dry::System::Container) do
      register_provider(:cache, from: :mankai_cache) do
        after(:start) do
          target["notifications"].subscribe(:"mankai.cache.fetch") { |event| events << event.payload }
        end
      end
    end
    app.register("notifications", Dry::Monitor::Notifications.new(:test))

    app["cache"].fetch("a") { |_key| 1 }
    expect(events).to contain_exactly(include(key: "a", hit: false, time: kind_of(Numeric)))
  end

  it "closes the store when the container stops" do
    store = Mankai::Cache::Stores::Null.new
    allow(store).to receive(:close)
    app = container { |config| config.store = store }
    app.start(:cache)
    app.stop(:cache)
    expect(store).to have_received(:close)
  end
end
