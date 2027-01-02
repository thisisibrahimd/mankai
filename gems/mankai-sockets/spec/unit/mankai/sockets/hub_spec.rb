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

    allow(observed_hub).to receive(:warn)
    listener.call(Mankai::Sockets::Broadcast.new(
      stream: described_class::CONTROL_STREAM, id: 1, payload: "{not-json"
    ))

    expect(observed_hub).not_to have_received(:warn)
    expect(warnings.length).to eq(1)
    expect(warnings.first.first).to include("invalid control message")
    expect(instrumenter.events.map(&:first)).to include(:error)
  end

  it "ignores valid non-object JSON control payloads without raising or logging raw payloads" do
    warnings = []
    logger = Object.new
    logger.define_singleton_method(:warn) { |msg, **kwargs| warnings << [msg, kwargs] }
    observed_hub = described_class.new(backend: backend, sessions: sessions, logger: logger)
    observed_hub.start
    listener = backend.subscriptions.last[1]

    ["null", "[1]", "123", "true", '"secret-token"'].each do |payload|
      expect do
        listener.call(Mankai::Sockets::Broadcast.new(
          stream: described_class::CONTROL_STREAM, id: 1, payload: payload
        ))
      end.not_to raise_error
    end

    expect(warnings.length).to eq(5)
    expect(warnings.map(&:last)).to all(have_key(:type))
    expect(warnings.inspect).not_to include("secret-token")
  end

  it "calls backend.subscribe and unsubscribe outside @mutex and rolls back only newly added streams" do
    reentrant_backend = Class.new do
      attr_reader :subscriptions, :unsubscriptions

      def initialize
        @subscriptions = []
        @unsubscriptions = []
      end

      def subscribe(stream, listener)
        @subscriptions << stream
        if stream == "reentrant:1"
          listener.call(Mankai::Sockets::Broadcast.new(stream: stream, id: 1, payload: "{}"))
        elsif stream == "fail:2"
          raise "subscribe boom"
        end
      end

      def unsubscribe(stream, listener)
        @unsubscriptions << stream
        return unless stream == "reentrant:1"

        listener.call(Mankai::Sockets::Broadcast.new(stream: stream, id: 2, payload: "{}"))
      end
    end.new

    live_hub = described_class.new(backend: reentrant_backend, sessions: sessions)
    a = session.new(:a)
    live_hub.add(a, [Mankai::Sockets::Stream.of("reentrant", 1)])
    expect(a.received.size).to eq(1)

    # Removing calls backend.unsubscribe outside @mutex (reentrant broadcast does not deadlock).
    expect { live_hub.remove(a, ["reentrant:1"]) }.not_to raise_error
    expect(reentrant_backend.unsubscriptions).to include("reentrant:1")

    # Pre-existing stream on the same session survives rollback of a failed add.
    b = session.new(:b)
    live_hub.add(b, [Mankai::Sockets::Stream.of("existing", 1)])
    expect do
      live_hub.add(b, [
        Mankai::Sockets::Stream.of("existing", 1),
        Mankai::Sockets::Stream.of("new", 1),
        Mankai::Sockets::Stream.of("fail", 2)
      ])
    end.to raise_error(RuntimeError, "subscribe boom")

    expect(live_hub.instance_variable_get(:@streams)).to have_key("existing:1")
    expect(live_hub.instance_variable_get(:@streams)).not_to have_key("new:1")
    expect(live_hub.instance_variable_get(:@streams)).not_to have_key("fail:2")
    expect(reentrant_backend.unsubscriptions).to include("new:1")
    expect(reentrant_backend.unsubscriptions).not_to include("existing:1")
  end

  it "serializes concurrent adds on the same stream so a failing first add still leaves the second subscribed" do
    first_entered = Queue.new
    release_first = Queue.new
    calls = 0
    mutex = Mutex.new
    active = Set.new

    gated_backend = Object.new
    gated_backend.define_singleton_method(:subscribe) do |stream, _listener|
      attempt = mutex.synchronize { calls += 1 }
      if attempt == 1
        first_entered << true
        release_first.pop
        raise "transient subscribe error"
      end
      mutex.synchronize { active << stream }
    end
    gated_backend.define_singleton_method(:unsubscribe) do |stream, _listener|
      mutex.synchronize { active.delete(stream) }
    end

    live_hub = described_class.new(backend: gated_backend, sessions: sessions)
    stream = Mankai::Sockets::Stream.of("chat", 1)
    s1 = session.new(:s1)
    s2 = session.new(:s2)

    t1 = Thread.new do
      live_hub.add(s1, [stream])
    rescue RuntimeError => exception
      exception
    end
    first_entered.pop

    t2 = Thread.new { live_hub.add(s2, [stream]) }
    Thread.pass until t2.status == "sleep"
    release_first << true

    expect(t1.value).to be_a(RuntimeError)
    expect { t2.value }.not_to raise_error
    expect(active).to include("chat:1")
    expect(live_hub.instance_variable_get(:@streams)["chat:1"]).to eq(Set[s2])
  end

  it "continues unsubscribing remaining streams when backend.unsubscribe raises on an earlier stream" do
    unsubscribed = []
    flaky_backend = Object.new
    flaky_backend.define_singleton_method(:subscribe) { |_stream, _listener| nil }
    flaky_backend.define_singleton_method(:unsubscribe) do |stream, _listener|
      unsubscribed << stream
      raise "unsub failed" if stream == "a:1"
    end

    live_hub = described_class.new(backend: flaky_backend, sessions: sessions)
    s = session.new(:s)
    live_hub.add(s, [Mankai::Sockets::Stream.of("a", 1), Mankai::Sockets::Stream.of("b", 2)])

    expect { live_hub.remove(s) }.to raise_error(RuntimeError, "unsub failed")
    expect(unsubscribed).to eq(["a:1", "b:2"])
  end

  it "isolates per-session delivery and control errors and survives non-String control payloads" do
    warnings = []
    logger = Object.new
    logger.define_singleton_method(:warn) { |msg, **kwargs| warnings << [msg, kwargs] }
    instrumenter = SocketsSpecHelpers::Fakes::Instrumenter.new
    observed_hub = described_class.new(backend: backend, sessions: sessions, logger: logger, instrumenter: instrumenter)
    observed_hub.start
    control_listener = backend.subscriptions.last[1]

    broken = Object.new
    broken.define_singleton_method(:id) { :broken }
    broken.define_singleton_method(:broadcast_received) { |_b| raise "session exploded" }
    broken.define_singleton_method(:close_requested) { |_code| raise "close exploded" }
    healthy = session.new(:healthy)

    observed_hub.add(broken, [Mankai::Sockets::Stream.of("room", 1)])
    observed_hub.add(healthy, [Mankai::Sockets::Stream.of("room", 1)])
    broadcast = Mankai::Sockets::Broadcast.new(stream: "room:1", id: 1, payload: "{}")
    stream_listener = backend.subscriptions.find { |name, _| name == "room:1" }[1]

    expect { stream_listener.call(broadcast) }.not_to raise_error
    expect(healthy.received).to eq([broadcast])
    expect(instrumenter.events.map(&:first)).to include(:error)

    sessions.claim(broken, "user:1", 10)
    sessions.claim(healthy, "user:1", 10)
    expect do
      control_listener.call(Mankai::Sockets::Broadcast.new(
        stream: described_class::CONTROL_STREAM, id: 2, payload: JSON.generate(disconnect: "user:1")
      ))
    end.not_to raise_error
    expect(healthy.closed).to eq([Mankai::Sockets::CloseCode::UNAUTHORIZED])

    bad_broadcast = Struct.new(:stream, :id, :payload).new(described_class::CONTROL_STREAM, 3, 123)
    expect { control_listener.call(bad_broadcast) }.not_to raise_error
    expect(warnings).not_to be_empty
  end
end
