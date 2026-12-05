# frozen_string_literal: true

require "mankai/sockets/testing"

RSpec.describe DemoApp::Channels::Chat do
  include Mankai::Sockets::Testing::Channels
  include Mankai::Sockets::Testing::Matchers

  subject(:channel) { described_class.new(post_message: post_message) }

  let(:broadcaster) { Mankai::Sockets::Testing::RecordingBroadcaster.new }
  let(:post_message) { DemoApp::Operations::PostMessage.new(broadcaster: broadcaster) }
  let(:subscription) do
    subscription_for(params: {room: 1}, identity: Mankai::Sockets::Identity.new(key: "user:7", value: "7"))
  end

  it "joins the room's stream" do
    result = channel.subscribe(subscription)

    expect(result.value![:streams]).to eq([Mankai::Sockets::Stream.of("chat", 1)])
  end

  it "broadcasts what was said" do
    result = channel.receive(subscription, message("speak", body: "hi"))

    expect(result).to be_success
    expect(broadcaster).to have_broadcast(
      Mankai::Sockets::Stream.of("chat", 1), a_hash_including(body: "hi", user_id: "7")
    )
  end

  it "fails on an empty message, so the client's perform rejects" do
    result = channel.receive(subscription, message("speak", body: " "))

    expect(result).to eq(Failure(:empty_body))
    expect(broadcaster.broadcasts).to be_empty
  end
end
