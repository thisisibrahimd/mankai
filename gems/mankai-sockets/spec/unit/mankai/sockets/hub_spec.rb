# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Hub do
  subject(:hub) { described_class.new(backend: backend, sessions: sessions) }

  let(:backend) do
    Class.new do
      attr_reader :subscriptions, :unsubscriptions

      def initialize
        @subscriptions = []
        @unsubscriptions = []
      end

      def subscribe(stream, listener)
        @subscriptions << [stream, listener]
      end

      def unsubscribe(stream, listener)
        @unsubscriptions << [stream, listener]
      end
    end.new
  end
  let(:sessions) { Mankai::Sockets::Sessions.new }
  let(:session) do
    Class.new do
      attr_reader :id, :received, :closed

      def initialize(id)
        @id = id
        @received = []
        @closed = []
      end

      def broadcast_received(broadcast)
        @received << broadcast
      end

      def close_requested(code)
        @closed << code
      end
    end
  end

  it "subscribes to the backend once per stream" do
    hub.add(session.new(:a), [Mankai::Sockets::Stream.of("chat", 1)])
    hub.add(session.new(:b), [Mankai::Sockets::Stream.of("chat", 1)])
    expect(backend.subscriptions.map(&:first)).to eq(["chat:1"])
  end

  it "unsubscribes when the last session leaves" do
    a = session.new(:a)
    b = session.new(:b)
    hub.add(a, [Mankai::Sockets::Stream.of("chat", 1)])
    hub.add(b, [Mankai::Sockets::Stream.of("chat", 1)])
    hub.remove(a)
    expect(backend.unsubscriptions).to be_empty
    hub.remove(b)
    expect(backend.unsubscriptions.map(&:first)).to eq(["chat:1"])
  end

  it "delivers only to sessions on that stream" do
    a = session.new(:a)
    b = session.new(:b)
    hub.add(a, [Mankai::Sockets::Stream.of("chat", 1)])
    hub.add(b, [Mankai::Sockets::Stream.of("chat", 2)])
    listener = backend.subscriptions.first[1]
    listener.call(Mankai::Sockets::Broadcast.new(stream: "chat:1", id: 1, payload: "{}"))
    expect(a.received.size).to eq(1)
    expect(b.received).to be_empty
  end

  it "closes identities named in the control stream" do
    target = session.new(:a)
    sessions.claim(target, "user:1", 5)
    hub.start
    listener = backend.subscriptions.last[1]
    listener.call(Mankai::Sockets::Broadcast.new(
      stream: described_class::CONTROL_STREAM, id: 1, payload: JSON.generate(disconnect: "user:1")
    ))
    expect(target.closed.map(&:code)).to eq([4401])
  end

  it "ignores unknown control payloads" do
    hub.start
    listener = backend.subscriptions.last[1]
    expect do
      listener.call(Mankai::Sockets::Broadcast.new(
        stream: described_class::CONTROL_STREAM, id: 1, payload: JSON.generate(other: 1)
      ))
    end.not_to raise_error
  end

  it "logs and instruments invalid control JSON instead of calling Kernel#warn" do
    warnings = []
    logger = Object.new
    logger.define_singleton_method(:warn) { |msg, **kwargs| warnings << [msg, kwargs] }
    instrumenter = SocketsSpecHelpers::Fakes::Instrumenter.new
    observed_hub = described_class.new(backend: backend, sessions: sessions, logger: logger, instrumenter: instrumenter)
    observed_hub.start
    listener = backend.subscriptions.last[1]

    expect(observed_hub).not_to receive(:warn)
    listener.call(Mankai::Sockets::Broadcast.new(
      stream: described_class::CONTROL_STREAM, id: 1, payload: "{not-json"
    ))

    expect(warnings.length).to eq(1)
    expect(warnings.first.first).to include("invalid control message")
    expect(instrumenter.events.map(&:first)).to include(:error)
  end

  it "ignores valid non-object JSON control payloads without raising" do
    hub.start
    listener = backend.subscriptions.last[1]

    ["null", "[1]", "123", "true", '"disconnect"'].each do |payload|
      expect do
        listener.call(Mankai::Sockets::Broadcast.new(
          stream: described_class::CONTROL_STREAM, id: 1, payload: payload
        ))
      end.not_to raise_error
    end
  end

  it "calls backend.subscribe and unsubscribe outside @mutex and rolls back @streams on subscribe failure" do
    reentrant_received = []
    reentrant_backend = Class.new do
      attr_reader :unsubscriptions

      def initialize
        @unsubscriptions = []
        @fail_second = false
      end

      def subscribe(stream, listener)
        if stream == "reentrant:1"
          listener.call(Mankai::Sockets::Broadcast.new(stream: stream, id: 1, payload: "{}"))
        elsif stream == "fail:2"
          raise "subscribe boom"
        end
      end

      def unsubscribe(stream, _listener)
        @unsubscriptions << stream
      end
    end.new

    live_hub = described_class.new(backend: reentrant_backend, sessions: sessions)
    a = session.new(:a)
    live_hub.add(a, [Mankai::Sockets::Stream.of("reentrant", 1)])
    reentrant_received.concat(a.received)
    expect(reentrant_received.size).to eq(1)

    b = session.new(:b)
    expect do
      live_hub.add(b, [Mankai::Sockets::Stream.of("ok", 1), Mankai::Sockets::Stream.of("fail", 2)])
    end.to raise_error(RuntimeError, "subscribe boom")

    expect(live_hub.instance_variable_get(:@streams)).not_to have_key("ok:1")
    expect(live_hub.instance_variable_get(:@streams)).not_to have_key("fail:2")
    expect(reentrant_backend.unsubscriptions).to include("ok:1")
  end
end
