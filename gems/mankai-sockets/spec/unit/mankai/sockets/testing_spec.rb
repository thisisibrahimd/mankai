# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Testing do
  subject(:broadcaster) { described_class::RecordingBroadcaster.new }

  let(:stream) { Mankai::Sockets::Stream.of("chat", 1) }

  it "records broadcasts" do
    expect(broadcaster.call(stream, body: "hi")).to be_success
    expect(broadcaster.broadcasts).to eq([[stream, {body: "hi"}]])
  end

  it "matches streams and data" do
    broadcaster.call(stream, body: "hi")
    expect(described_class.have_broadcast(stream, body: "hi").matches?(broadcaster)).to be(true)
    expect(described_class.have_broadcast(stream, body: "no").matches?(broadcaster)).to be(false)
    expect(described_class.have_broadcast(Mankai::Sockets::Stream.of("chat", 2)).matches?(broadcaster)).to be(false)
    expect(described_class.have_broadcast(stream).matches?(broadcaster)).to be(true)
  end

  it "has a failure message" do
    matcher = described_class.have_broadcast(stream, body: "hi")
    expect(matcher.matches?(broadcaster)).to be(false)
    expect(matcher.failure_message).to include("chat:1")
  end

  it "provides a minitest assertion" do
    broadcaster.call(stream, body: "hi")
    expect { described_class.assert_broadcast(broadcaster, stream, body: "hi") }.not_to raise_error
    expect { described_class.assert_broadcast(broadcaster, stream, body: "no") }.to raise_error(RuntimeError)
  end

  describe "Matchers" do
    include Mankai::Sockets::Testing::Matchers

    it "works with expect().to and composable matchers" do
      broadcaster.call(stream, body: "hi", sent_at: "now")
      expect(broadcaster).to have_broadcast(stream, a_hash_including(body: "hi"))
      expect(broadcaster).to have_broadcast(stream)
      expect(broadcaster).not_to have_broadcast(stream, body: "hi")
      expect(broadcaster).not_to have_broadcast(Mankai::Sockets::Stream.of("chat", 2))
    end

    it "fails the example when nothing matches" do
      expect { expect(broadcaster).to have_broadcast(stream, body: "hi") }
        .to raise_error(RSpec::Expectations::ExpectationNotMetError, /"chat:1" with \{(?:body: |:body=>)"hi"\}/)
    end

    it "asserts with keyword data" do
      broadcaster.call(stream, body: "hi")
      expect(assert_broadcast(broadcaster, stream, body: "hi")).to be(true)
    end
  end

  it "builds subscriptions and messages without freezing caller hashes" do
    helper = Object.new.extend(described_class::Channels)
    params = {room: 1}
    data = {body: "hi"}
    subscription = helper.subscription_for(params: params)
    message = helper.message("speak", data)

    expect(subscription.params).to eq(room: 1)
    expect(subscription.params).to be_frozen
    expect(params).not_to be_frozen
    expect(message.data).to eq(body: "hi")
    expect(message.data).to be_frozen
    expect(data).not_to be_frozen
  end

  it "returns a defensive copy from RecordingBroadcaster#broadcasts" do
    broadcaster.call(stream, body: "hi")
    copy = broadcaster.broadcasts
    copy.clear
    expect(broadcaster.broadcasts).to eq([[stream, {body: "hi"}]])
  end
end
