# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Backends::Memory do
  subject(:backend) { described_class.new }

  it_behaves_like "a mankai-sockets backend"

  it "delivers synchronously in publish" do
    received = []
    backend.subscribe("chat", ->(message) { received << message.id })
    backend.publish("chat", "{}")
    expect(received).to eq([1])
  end
end

RSpec.describe Mankai::Sockets::Backends::Memory, "locking" do
  subject(:backend) { described_class.new }

  it "calls listeners without holding its lock, so they may use the backend" do
    received = []
    backend.subscribe("chat", lambda do |message|
      backend.subscribe("other", ->(_message) {})
      received << message.id
    end)
    expect { backend.publish("chat", "{}") }.not_to raise_error
    expect(received).to eq([1])
  end

  it "does not deadlock with a hub that subscribes while delivering" do
    sessions = Mankai::Sockets::Sessions.new
    hub = Mankai::Sockets::Hub.new(backend: backend, sessions: sessions)
    session = Object.new
    session.define_singleton_method(:broadcast_received) { |_broadcast| sleep 0.001 }
    hub.add(session, [Mankai::Sockets::Stream.of("chat", 1)])
    publisher = Thread.new { 200.times { backend.publish("chat:1", "{}") } }
    subscriber = Thread.new { 200.times { |i| hub.add(session, [Mankai::Sockets::Stream.of("room", i)]) } }
    expect([publisher.join(5), subscriber.join(5)]).to all(be_a(Thread))
  end
end
