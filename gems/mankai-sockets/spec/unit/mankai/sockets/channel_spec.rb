# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Channel do
  let(:subscription) { Mankai::Sockets::Subscription.new(id: "s1", channel: "chat") }

  let(:param_channel_class) do
    Class.new(described_class) do
      params do
        required(:room).filled(:integer)
      end

      def subscribe(subscription)
        Success(streams: [Mankai::Sockets::Stream.of("chat", subscription.params[:room])])
      end
    end
  end

  it "requires subscribe to be overridden" do
    expect { described_class.new.subscribe(subscription) }.to raise_error(NotImplementedError)
  end

  it "defaults receive and unsubscribe" do
    channel = described_class.new
    message = Mankai::Sockets::Message.new(name: "speak")
    expect(channel.receive(subscription, message)).to be_failure
    expect(channel.unsubscribe(subscription)).to be_nil
  end

  it "validates params with the declared schema" do
    channel = param_channel_class.new
    expect(channel.validate_params(room: 42)).to be_success
    expect(channel.validate_params(room: "no")).to be_failure
  end

  it "requires empty params without a schema" do
    expect(described_class.new.validate_params({})).to be_success
    expect(described_class.new.validate_params(room: 42)).to be_failure
  end

  it "returns the streams from subscribe" do
    expect(param_channel_class.new.subscribe(subscription.with(params: {room: 42})).value![:streams])
      .to eq([Mankai::Sockets::Stream.of("chat", 42)])
  end
end
