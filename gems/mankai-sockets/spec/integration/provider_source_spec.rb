# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Mankai::Sockets::ProviderSource do
  def container(&configure)
    Class.new(Dry::System::Container) do
      register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
        configure do |config|
          config.allowed_origins = :same_origin
          config.authenticator = ->(_request, _subject) { nil }
          config.allow_anonymous = true
          config.channels = {}
          configure&.call(config)
        end
      end
    end
  end

  let(:valid_config) do
    lambda do |config|
      config.channels = {"chat" => "channels.chat"}
    end
  end

  before do
    stub_const("TestChannel", Class.new(Mankai::Sockets::Channel))
  end

  it "registers the components" do
    app = container(&valid_config)
    app.register("channels.chat", TestChannel.new)
    app.start(:sockets)
    expect(app.key?("sockets.endpoint")).to be(true)
    expect(app.key?("sockets.server")).to be(true)
    expect(app.key?("sockets.broadcaster")).to be(true)
    expect(app.key?("sockets.backend")).to be(true)
    expect(app.key?("sockets.channels")).to be(true)
    expect(app["sockets.endpoint"]).to be_a(Mankai::Sockets::Endpoint)
    expect(app["sockets.backend"]).to be_a(Mankai::Sockets::Backends::Memory)
  end

  it "starts no threads" do
    app = container(&valid_config)
    app.register("channels.chat", TestChannel.new)
    before_threads = Thread.list.length
    app.start(:sockets)
    expect(Thread.list.length).to eq(before_threads)
  ensure
    app.stop(:sockets)
  end

  it "registers tokens when a token_secret is configured" do
    app = container do |config|
      valid_config.call(config)
      config.token_secret = "s" * 32
    end
    app.register("channels.chat", TestChannel.new)
    app.start(:sockets)
    expect(app["sockets.tokens"]).to be_a(Mankai::Sockets::Tokens)
  ensure
    app.stop(:sockets)
  end

  it "starts when a channel depends on the provider's own components" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "lib", "channels"))
      File.write(File.join(root, "lib", "channels", "chat.rb"), <<~RUBY)
        module Channels
          class Chat < Mankai::Sockets::Channel
            attr_reader :broadcaster

            def initialize
              @broadcaster = SpecApp["sockets.broadcaster"]
              super
            end
          end
        end
      RUBY
      app = container(&valid_config)
      app.configure do |config|
        config.root = root
        config.component_dirs.add("lib")
      end
      stub_const("SpecApp", app)

      app.start(:sockets)
      expect(app["sockets.channels"].fetch("chat").value!.broadcaster).to be_a(Mankai::Sockets::Broadcaster)
    ensure
      app&.stop(:sockets)
      Object.send(:remove_const, :Channels) if defined?(Channels)
    end
  end

  it "validates configuration at boot" do
    [lambda { |c| c.allowed_origins = nil },
     lambda { |c| c.authenticator = nil; c.allow_anonymous = false },
     lambda { |c| c.authenticator = "not-callable" },
     lambda { |c| c.channels = {} },
     lambda { |c| c.channels = nil },
     lambda { |c| c.token_secret = "short" },
     lambda { |c| c.token_secret = 123 },
     lambda { |c| c.executor_threads = 0 },
     lambda { |c| c.max_frame_size = -1 }].each do |change|
      cfg = container do |config|
        valid_config.call(config)
        change.call(config)
      end
      expect { cfg.start(:sockets) }.to raise_error(Mankai::Sockets::ConfigurationError)
    end
  end

  it "registers notification events during prepare before start" do
    registered = []
    bus = Object.new
    bus.define_singleton_method(:register_event) { |id| registered << id }
    bus.define_singleton_method(:instrument) { |_id, _payload = {}, &block| block&.call }

    app = container(&valid_config)
    app.register("notifications", bus)
    app.register("channels.chat", TestChannel.new)
    app.prepare(:sockets)

    expect(registered).to include(:"mankai.sockets.connect", :"mankai.sockets.broadcast")
  end

  it "picks up notifications registered after prepare and resets channel map when retrying start" do
    registered = []
    bus = Object.new
    bus.define_singleton_method(:register_event) { |id| registered << id }
    bus.define_singleton_method(:instrument) { |_id, _payload = {}, &block| block&.call }

    app = container do |config|
      valid_config.call(config)
      config.allowed_origins = nil
    end
    app.register("channels.chat", TestChannel.new)
    source = app.providers[:sockets].source
    source.prepare
    expect(registered).to be_empty

    app.register("notifications", bus)
    expect { source.start }.to raise_error(Mankai::Sockets::ConfigurationError)

    source.config.allowed_origins = :same_origin
    source.start
    expect(registered).to include(:"mankai.sockets.connect", :"mankai.sockets.broadcast")
    source.stop
  end
end
