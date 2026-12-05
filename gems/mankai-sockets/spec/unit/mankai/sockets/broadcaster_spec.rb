# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Broadcaster do
  subject(:broadcaster) { described_class.new(backend: backend, max_payload_size: 20, instrumenter: instrumenter) }

  let(:backend) { Mankai::Sockets::Backends::Memory.new }
  let(:instrumenter) { SocketsSpecHelpers::Fakes::Instrumenter.new }

  it "publishes a JSON payload and emits an event" do
    expect(broadcaster.call(Mankai::Sockets::Stream.of("chat", 1), body: "hi")).to be_success
    expect(instrumenter.events.first[0]).to eq(:broadcast)
    expect(instrumenter.events.first[1][:bytes]).to be_positive
  end

  it "requires a Stream and a Hash" do
    expect { broadcaster.call("chat", {}) }.to raise_error(ArgumentError)
    expect { broadcaster.call(Mankai::Sockets::Stream.of("chat"), "no") }.to raise_error(ArgumentError)
  end

  it "refuses oversized payloads" do
    expect(broadcaster.call(Mankai::Sockets::Stream.of("chat"), body: "x" * 100)).to eq(Dry::Monads::Failure(:too_large))
  end
end
