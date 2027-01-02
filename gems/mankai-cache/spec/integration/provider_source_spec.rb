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

  it "registers a memory cache with JSON serialization by default" do
    cache = container.then { |c| c["cache"] }
    expect(cache).to be_a(Mankai::Cache)
    expect(cache.store).to be_a(Mankai::Cache::Stores::Memory)
    expect(cache.coder.serializer).to be(Mankai::Cache::Serializers::JSON)
    expect(cache.fetch("a") { |_key| 1 }).to eq(1)
  end

  it "builds stores by name, with options" do
    dir = Dir.mktmpdir
    cache = container { |config|
      config.store = :file
      config.store_options = {path: dir}
      config.namespace = "app"
      config.expires_in = 60
      config.serializer = :marshal
      config.max_decompressed_size = 4096
    }["cache"]

    expect(cache.store).to be_a(Mankai::Cache::Stores::File)
    expect(cache.store.path).to eq(dir)
    expect(cache.key_for("a")).to eq("app:a")
    expect(cache.expires_in).to eq(60)
    expect(cache.coder.serializer).to be(Mankai::Cache::Serializers::Marshal)
    expect(cache.coder.max_decompressed_size).to eq(4096)
  ensure
    FileUtils.rm_rf(dir)
  end

  it "needs a path for the file store outside a Hanami app" do
    expect { container { |config| config.store = :file }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /path/)
    expect {
      container { |config|
        config.store = :file
        config.store_options = {path: nil}
      }["cache"]
    }.to raise_error(Mankai::Cache::ConfigurationError, /path/)
    expect {
      container { |config|
        config.store = :file
        config.store_options = {path: ""}
      }["cache"]
    }.to raise_error(Mankai::Cache::ConfigurationError, /path/)
  end

  it "defaults nil or omitted :file path to Hanami.app.root/tmp/cache when inside a Hanami app" do
    dir = Dir.mktmpdir("mankai-hanami")
    fake_app = double(root: Pathname.new(dir))
    stub_const("Hanami", Module.new)
    allow(Hanami).to receive_messages(app?: true, app: fake_app)

    cache = container { |config|
      config.store = :file
      config.store_options = {path: nil}
    }["cache"]
    expect(cache.store.path).to eq(File.expand_path(File.join(dir, "tmp", "cache")))

    expect {
      container { |config|
        config.store = :file
        config.store_options = {path: ""}
      }["cache"]
    }.to raise_error(Mankai::Cache::ConfigurationError, /path/)
  ensure
    FileUtils.rm_rf(dir)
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

  it "registers cache events during prepare before start" do
    app = container
    notifications = Dry::Monitor::Notifications.new(:test)
    app.register("notifications", notifications)
    app.prepare(:cache)

    %w[read read_multi fetch exist write write_multi delete delete_multi increment clear cleanup].each do |name|
      expect { notifications.subscribe(:"mankai.cache.#{name}") { nil } }.not_to raise_error
    end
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

  it "does not close a caller-provided or shared store when the container stops" do
    store = Mankai::Cache::Stores::Null.new
    allow(store).to receive(:close)
    app = container { |config| config.store = store }
    app.start(:cache)
    app.stop(:cache)
    expect(store).not_to have_received(:close)
  end

  it "closes an owned built-in or factory-created store when the container stops" do
    factory_store = Mankai::Cache::Stores::Null.new
    allow(factory_store).to receive(:close)
    app = container { |config| config.store = ->(_target) { factory_store } }
    app.start(:cache)
    app.stop(:cache)
    expect(factory_store).to have_received(:close)

    memory_app = container { |config| config.store = :memory }
    memory_app.start(:cache)
    memory_store = memory_app["cache"].store
    allow(memory_store).to receive(:close).and_call_original
    memory_app.stop(:cache)
    expect(memory_store).to have_received(:close)
  end

  it "allows notifications_key: nil without raising NoMethodError" do
    app = container { |config| config.notifications_key = nil }
    expect { app.prepare(:cache) }.not_to raise_error
    cache = app["cache"]
    expect(cache.instrumenter.notifications).to be_nil
    expect(cache.fetch("a") { |_key| 1 }).to eq(1)
  end

  it "raises ConfigurationError for invalid notifications_key, clock, compress_threshold, and store_options" do
    [123, "", :"", ".", ".."].each do |bad_key|
      expect { container { |config| config.notifications_key = bad_key }.prepare(:cache) }
        .to raise_error(Mankai::Cache::ConfigurationError, /notifications_key/)
    end
    expect { container { |config| config.clock = :not_callable }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /clock/)
    expect { container { |config| config.compress_threshold = -1 }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /compress_threshold/)
    expect { container { |config| config.compress_threshold = nil }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /compress_threshold/)
    expect { container { |config| config.store_options = {unknown_option: true} }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /invalid store_options/)
    Dir.mktmpdir do |dir|
      expect {
        container { |config|
          config.store = :file
          config.store_options = {path: dir, unknown_option: true}
        }["cache"]
      }.to raise_error(Mankai::Cache::ConfigurationError, /invalid store_options/)
    end
    expect {
      container { |config|
        config.store = :null
        config.store_options = {unknown_option: true}
      }["cache"]
    }.to raise_error(Mankai::Cache::ConfigurationError, /invalid store_options/)
    expect { container { |config| config.store_options = "not a hash" }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /store_options/)
    expect { container { |config| config.store_options = {"size" => 1024} }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /store_options/)
    expect { container { |config| config.store = ->(_target) { Object.new } }["cache"] }
      .to raise_error(Mankai::Cache::ConfigurationError, /store factory/)
  end

  it "validates coder and cache settings before invoking a store factory so no store leaks on error" do
    built = false
    factory = ->(_target) {
      built = true
      Mankai::Cache::Stores::Null.new
    }
    bad_numeric = Class.new(Numeric).new

    [
      ->(c) { c.serializer = :bogus },
      ->(c) { c.max_key_size = 10 },
      ->(c) { c.expires_in = Float::NAN },
      ->(c) { c.expires_in = bad_numeric }
    ].each do |configure_bad|
      built = false
      expect {
        container { |config|
          config.store = factory
          configure_bad.call(config)
        }["cache"]
      }.to raise_error(Mankai::Cache::ConfigurationError)
      expect(built).to be(false)
    end
  end

  it "closes an owned store (but not a caller-owned store) if Cache.new fails and supports double stop and retry" do
    owned_store = Mankai::Cache::Stores::Null.new
    allow(owned_store).to receive(:close)
    allow(Mankai::Cache).to receive(:new).and_raise(RuntimeError, "init boom")

    expect { container { |config| config.store = ->(_target) { owned_store } }.start(:cache) }
      .to raise_error(RuntimeError, "init boom")
    expect(owned_store).to have_received(:close).once

    caller_store = Mankai::Cache::Stores::Null.new
    allow(caller_store).to receive(:close)
    expect { container { |config| config.store = caller_store }.start(:cache) }
      .to raise_error(RuntimeError, "init boom")
    expect(caller_store).not_to have_received(:close)

    allow(Mankai::Cache).to receive(:new).and_call_original
    minimal_store = Class.new do
      def read(_key) = nil
      def write(_key, _value, **_opts) = true
    end.new
    app = container { |config| config.store = ->(_target) { minimal_store } }
    app.start(:cache)
    expect { app.stop(:cache) }.not_to raise_error
    expect { app.stop(:cache) }.not_to raise_error
  end

  it "raises ConfigurationError on start when expires_in is non-finite, Complex, or malformed Numeric" do
    no_to_f = Class.new(Numeric).new
    raising_to_f = Class.new(Numeric) { def to_f = raise("boom") }.new
    non_float_to_f = Class.new(Numeric) { def to_f = "60" }.new
    fake_finite = Class.new(Numeric) do
      def to_f = Struct.new(:finite?).new(true)
    end.new

    [Float::NAN, Float::INFINITY, -Float::INFINITY, Complex(1, 0), false, "60",
     no_to_f, raising_to_f, non_float_to_f, fake_finite].each do |bad|
      expect { container { |config| config.expires_in = bad }["cache"] }
        .to raise_error(Mankai::Cache::ConfigurationError, /expires_in/)
    end
  end

  it "picks up notifications registered after prepare when start runs" do
    registered = []
    bus = Object.new
    bus.define_singleton_method(:register_event) { |id| registered << id }
    bus.define_singleton_method(:instrument) { |_id, _payload = {}, &block| block&.call }

    app = container
    app.prepare(:cache)
    expect(registered).to be_empty

    app.register("notifications", bus)
    app.start(:cache)
    expect(registered).to include(:"mankai.cache.read", :"mankai.cache.write")
  end
end
