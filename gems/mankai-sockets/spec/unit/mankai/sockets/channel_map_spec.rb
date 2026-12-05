# frozen_string_literal: true

RSpec.describe Mankai::Sockets::ChannelMap do
  let(:channel) { Class.new(Mankai::Sockets::Channel).new }
  let(:container) do
    ch = channel
    slices = {admin: {"channels.reports" => ch}}
    keys = ["channels.chat"]
    obj = Object.new
    obj.define_singleton_method(:key?) { |key| keys.include?(key) }
    obj.define_singleton_method(:[]) { |key| key == "channels.chat" ? ch : nil }
    obj.define_singleton_method(:slices) do
      slice = Object.new
      slice.define_singleton_method(:key?) { |key| slices.fetch(:admin).key?(key) }
      slice.define_singleton_method(:[]) { |key| slices.fetch(:admin)[key] }
      {admin: slice}
    end
    obj
  end

  it "maps public names to components" do
    map = described_class.new({"chat" => "channels.chat"}, container: container)
    expect(map.fetch("chat")).to be_success
    expect(map.fetch("chat").value!).to be(channel)
  end

  it "resolves the component on every call" do
    map = described_class.new({"chat" => "channels.chat"}, container: container)
    expect(map.fetch("chat").value!).to be(channel)
  end

  it "returns Failure for unknown names and non-channels" do
    map = described_class.new({"chat" => "channels.chat"}, container: container)
    expect(map.fetch("nope")).to eq(Dry::Monads::Failure(:unknown_channel))
    other = Object.new
    container.define_singleton_method(:[]) { |_key| other }
    expect(map.fetch("chat")).to eq(Dry::Monads::Failure(:unknown_channel))
  end

  it "resolves slice keys" do
    map = described_class.new({"admin:reports" => "admin:channels.reports"}, container: container)
    expect(map.fetch("admin:reports").value!).to be(channel)
  end

  it "resolves slice keys through the Hanami app when the container has no slices" do
    ch = channel
    admin = Object.new
    admin.define_singleton_method(:key?) { |key| key == "channels.reports" }
    admin.define_singleton_method(:[]) { |key| key == "channels.reports" ? ch : nil }
    app = Object.new
    app.define_singleton_method(:slices) { {admin: admin} }
    hanami = Module.new
    hanami.define_singleton_method(:app?) { true }
    hanami.define_singleton_method(:app) { app }
    stub_const("Hanami", hanami)
    plain = Object.new
    plain.define_singleton_method(:key?) { |_key| false }

    map = described_class.new({"admin:reports" => "admin:channels.reports"}, container: plain)
    expect(map.fetch("admin:reports").value!).to be(channel)
    expect { described_class.new({"x" => "missing:channels.reports"}, container: plain) }
      .to raise_error(Mankai::Sockets::ConfigurationError)
  end

  it "explains a channel key that fails to load" do
    container.define_singleton_method(:key?) { |_key| raise ArgumentError, "boom" }
    expect { described_class.new({"chat" => "channels.chat"}, container: container) }
      .to raise_error(Mankai::Sockets::ConfigurationError, /could not be loaded: ArgumentError: boom/)
  end

  it "rejects invalid config at construction" do
    [{}, {"Chat" => "channels.chat"}, {"chat" => "Object.const_get"},
     {"chat" => "channels.missing"}].each do |map|
      expect { described_class.new(map, container: container) }.to raise_error(Mankai::Sockets::ConfigurationError)
    end
  end
end
