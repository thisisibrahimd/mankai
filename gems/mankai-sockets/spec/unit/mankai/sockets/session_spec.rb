# frozen_string_literal: true

require "json"
require "rack"

RSpec.describe Mankai::Sockets::Session do
  subject(:session) do
    described_class.new(
      id: "session-1", socket: socket, mailbox: SocketsSpecHelpers::Fakes::Mailbox.new,
      request: Rack::Request.new({}), authentication: authentication,
      channels: SocketsSpecHelpers::Fakes::Channels.new(channel), hub: hub, sessions: sessions,
      limits: limits, instrumenter: instrumenter, clock: clock
    )
  end

  let(:socket) { SocketsSpecHelpers::Fakes::Socket.new }
  let(:hub) { SocketsSpecHelpers::Fakes::Hub.new }
  let(:sessions) { SocketsSpecHelpers::Fakes::Sessions.new }
  let(:instrumenter) { SocketsSpecHelpers::Fakes::Instrumenter.new }
  let(:clock) { SocketsSpecHelpers::FakeClock.new }
  let(:limits) do
    Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 2,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 1,
      hello_timeout: 10, heartbeat_interval: 15
    )
  end
  let(:authentication) { SocketsSpecHelpers::Fakes::Authentication.new }
  let(:channel) do
    Class.new(Mankai::Sockets::Channel) do
      params { required(:room).filled(:integer) }

      def subscribe(subscription)
        Success(streams: [Mankai::Sockets::Stream.of("chat", subscription.params[:room])], data: {room: subscription.params[:room]})
      end

      def receive(_subscription, message)
        message.name == "speak" ? Success(data: {ok: true}) : Failure(:unknown_action)
      end
    end.new
  end

  def send_frame(hash)
    session.text_received(JSON.generate(hash))
  end

  def frames
    socket.frames.map { |text| JSON.parse(text) }
  end

  it "welcomes a hello and tracks the identity" do
    send_frame(type: "hello")
    expect(frames.first).to eq("type" => "welcome", "session_id" => "session-1")
    expect(instrumenter.events.map(&:first)).to include(:connect)
  end

  it "rejects frames before hello" do
    send_frame(type: "ping")
    expect(socket.closes.first.code).to eq(4400)
  end

  it "rejects a second hello" do
    send_frame(type: "hello")
    send_frame(type: "hello")
    expect(socket.closes.last.code).to eq(4410)
  end

  it "closes with 4401 when authentication fails" do
    auth = SocketsSpecHelpers::Fakes::Authentication.new(failure: Mankai::Sockets::CloseCode::UNAUTHORIZED)
    allow(authentication).to receive(:call).and_wrap_original { |_m, *| auth.call(nil, nil, nil) }
    send_frame(type: "hello")
    expect(socket.closes.first.code).to eq(4401)
  end

  it "enforces the connection limit per identity" do
    sessions.add(double(id: "other", identity_key: "user:1"))
    send_frame(type: "hello")
    expect(socket.closes.first.code).to eq(4430)
  end

  it "keeps listening on streams that other subscriptions still use" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "subscribe", id: "s2", channel: "chat", params: {room: 1})

    send_frame(type: "unsubscribe", id: "s1")
    expect(hub.removed_streams).to be_empty

    send_frame(type: "unsubscribe", id: "s2")
    expect(hub.removed_streams).to eq([["chat:1"]])
  end

  describe "when the channel accepts but the subscription can't be registered" do
    let(:unsubscribed) { [] }
    let(:result) { {streams: [Mankai::Sockets::Stream.of("chat", 1)]} }
    let(:channel) do
      accepted = result
      log = unsubscribed
      Class.new(Mankai::Sockets::Channel) do
        define_method(:subscribe) { |_subscription| Success(accepted) }
        define_method(:unsubscribe) { |subscription| log << subscription.id }
      end.new
    end

    before { send_frame(type: "hello") }

    def subscribe
      send_frame(type: "subscribe", id: "s1", channel: "chat")
    end

    context "with streams that aren't Streams" do
      let(:result) { {streams: ["chat:1"]} }

      it "rejects it and undoes the channel's subscribe" do
        subscribe
        expect(frames.last).to include("type" => "rejected", "id" => "s1", "reason" => "invalid")
        expect(unsubscribed).to eq(["s1"])
      end
    end

    context "with a result that isn't a Hash" do
      let(:result) { nil }

      it "rejects it and undoes the channel's subscribe" do
        subscribe
        expect(frames.last).to include("type" => "rejected", "reason" => "invalid")
        expect(unsubscribed).to eq(["s1"])
      end
    end

    context "with data over max_payload_size" do
      let(:result) { {streams: [Mankai::Sockets::Stream.of("chat", 1)], data: {body: "x" * 70_000}} }

      it "rejects it and undoes the channel's subscribe" do
        subscribe
        expect(frames.last).to include("type" => "rejected", "reason" => "internal")
        expect(unsubscribed).to eq(["s1"])
      end
    end

    context "when registering raises after the streams were added" do
      before do
        allow(socket).to receive(:send_text).and_wrap_original do |original, text|
          raise IOError, "gone" if text.include?('"subscribed"')

          original.call(text)
        end
      end

      it "rejects it, stops its streams and undoes the channel's subscribe" do
        subscribe
        expect(frames.last).to include("type" => "rejected", "reason" => "internal")
        expect(hub.removed_streams).to eq([["chat:1"]])
        expect(unsubscribed).to eq(["s1"])

        send_frame(type: "action", id: "s1", name: "speak", ref: "r1")
        expect(frames.last).to include("type" => "error", "reason" => "invalid")
      end
    end
  end

  it "subscribes, sends data and rejects invalid subscriptions" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 42})
    expect(frames.last).to eq("type" => "subscribed", "id" => "s1", "data" => {"room" => 42})
    expect(hub.added.length).to eq(1)

    send_frame(type: "subscribe", id: "s2", channel: "unknown")
    expect(frames.last).to eq("type" => "rejected", "id" => "s2", "reason" => "invalid")

    send_frame(type: "subscribe", id: "s2", channel: "chat", params: {room: "bad"})
    expect(frames.last["reason"]).to eq("invalid")
  end

  it "closes on a duplicate subscription id" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    expect(socket.closes.first.code).to eq(4409)
  end

  it "enforces the subscription limit" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "subscribe", id: "s2", channel: "chat", params: {room: 2})
    send_frame(type: "subscribe", id: "s3", channel: "chat", params: {room: 3})
    expect(socket.closes.first.code).to eq(4429)
  end

  it "delivers broadcasts only to matching subscriptions" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    session.broadcast_received(Mankai::Sockets::Broadcast.new(
      stream: "chat:1", id: 1, payload: JSON.generate(body: "hi")
    ))
    expect(frames.last).to eq("type" => "message", "id" => "s1", "stream_id" => "chat:1", "data" => {"body" => "hi"})
    session.broadcast_received(Mankai::Sockets::Broadcast.new(
      stream: "chat:2", id: 2, payload: JSON.generate(body: "no")
    ))
    expect(frames.length).to eq(3)
  end

  it "acks actions and sends errors with a ref" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "action", id: "s1", name: "speak", data: {}, ref: "r1")
    expect(frames.last).to eq("type" => "ack", "ref" => "r1", "data" => {"ok" => true})
    send_frame(type: "action", id: "s1", name: "other", data: {}, ref: "r2")
    expect(frames.last).to eq("type" => "error", "ref" => "r2", "reason" => "unauthorized")
    send_frame(type: "action", id: "nope", name: "speak", ref: "r3")
    expect(frames.last).to eq("type" => "error", "ref" => "r3", "reason" => "invalid")
  end

  it "rejects oversized ack data exceeding max_payload_size" do
    channel.define_singleton_method(:receive) do |_subscription, _message|
      Dry::Monads::Success(data: {big: "x" * (limits.max_payload_size + 50)})
    end
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "action", id: "s1", name: "speak", data: {}, ref: "r-big")
    expect(frames.last).to eq("type" => "error", "ref" => "r-big", "reason" => "internal")
    expect(instrumenter.events.map(&:first)).to include(:error)
  end

  it "instruments each action with its outcome" do
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "action", id: "s1", name: "speak", data: {body: "secret"})
    send_frame(type: "action", id: "s1", name: "other", data: {})
    actions = instrumenter.events.select { |name, _payload| name == :action }.map(&:last)
    expect(actions).to eq([
      {session_id: "session-1", channel: "chat", subscription_id: "s1", action: "speak", outcome: :success},
      {session_id: "session-1", channel: "chat", subscription_id: "s1", action: "other", outcome: :failure}
    ])
  end

  it "instruments an action that raises as an error outcome" do
    channel.define_singleton_method(:receive) { |_subscription, _message| raise "boom" }
    send_frame(type: "hello")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "action", id: "s1", name: "speak", data: {}, ref: "r1")
    expect(frames.last).to eq("type" => "error", "ref" => "r1", "reason" => "internal")
    expect(instrumenter.events.map(&:first)).to include(:error)
    expect(instrumenter.events.select { |name, _| name == :action }.map { |_, payload| payload[:outcome] })
      .to eq([:error])
  end

  it "answers ping and unsubscribes" do
    send_frame(type: "hello")
    send_frame(type: "ping")
    expect(frames.last).to eq("type" => "pong")
    send_frame(type: "subscribe", id: "s1", channel: "chat", params: {room: 1})
    send_frame(type: "unsubscribe", id: "s1")
    expect(hub.removed.length).to be >= 1
    expect(instrumenter.events.map(&:first)).to include(:unsubscribe)
  end

  it "pings on ticks" do
    send_frame(type: "hello")
    session.clock_ticked(clock.now + 15)
    expect(frames.last).to eq("type" => "ping")
    expect(socket.pings).to eq(1)
  end

  it "closes a session that never said hello" do
    session.clock_ticked(clock.now + 10)
    expect(socket.closes.first.code).to eq(4408)
  end

  it "closes an idle session" do
    send_frame(type: "hello")
    session.clock_ticked(clock.now + 31)
    expect(socket.closes.first.code).to eq(4000)
  end

  it "closes idempotently and releases everything" do
    send_frame(type: "hello")
    session.close_requested(Mankai::Sockets::CloseCode::GOING_AWAY)
    session.close_requested(Mankai::Sockets::CloseCode::GOING_AWAY)
    expect(socket.closes.length).to eq(1)
    expect(socket.closes.first.code).to eq(1001)
    expect(instrumenter.events.count { |event| event.first == :disconnect }).to eq(1)
  end

  it "closes with SLOW_CONSUMER when a broadcast overflows the mailbox byte budget" do
    send_frame(type: "hello")
    oversized = Mankai::Sockets::Broadcast.new(
      stream: "chat:1", id: 1, payload: "x" * (limits.max_buffered_bytes + 1)
    )
    session.broadcast_received(oversized)
    session.broadcast_received(oversized)
    expect(socket.closes.map(&:code)).to eq([4008])
  end

  it "triggers read_paused? even on 0-byte text frames" do
    entered = Queue.new
    release = Queue.new
    pool = Mankai::Sockets::Executor.new(threads: 1, on_error: ->(error) { raise error })
    real_mailbox = Mankai::Sockets::Mailbox.new(executor: pool, high_water: 128)
    small_limits = Mankai::Sockets::Limits.new(
      max_frame_size: 1024, max_payload_size: 1024, max_subscriptions: 10,
      max_buffered_bytes: 128, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    slow_auth = Object.new
    slow_auth.define_singleton_method(:call) do |_request, _token, _id|
      entered << true
      release.pop
      Dry::Monads::Success(Mankai::Sockets::Identity.new(key: "u1"))
    end
    paused_session = described_class.new(
      id: "s-paused", socket: socket, mailbox: real_mailbox, request: Rack::Request.new({}),
      authentication: slow_auth, channels: SocketsSpecHelpers::Fakes::Channels.new(channel),
      hub: hub, sessions: sessions, limits: small_limits, instrumenter: instrumenter, clock: clock
    )

    paused_session.text_received(JSON.generate(type: "hello"))
    expect(entered.pop(timeout: 2)).to be(true)

    paused_session.text_received("")
    paused_session.text_received("")
    expect(paused_session).to be_read_paused
  ensure
    release << true
    pool&.shutdown(2)
  end

  it "completes hub, session, and socket teardown in finish even when a channel disappears" do
    channels = SocketsSpecHelpers::Fakes::Channels.new(channel)
    live = described_class.new(
      id: "session-finish", socket: socket, mailbox: SocketsSpecHelpers::Fakes::Mailbox.new,
      request: Rack::Request.new({}), authentication: authentication,
      channels: channels, hub: hub, sessions: sessions,
      limits: limits, instrumenter: instrumenter, clock: clock
    )

    live.text_received(JSON.generate(type: "hello"))
    live.text_received(JSON.generate(type: "subscribe", id: "s1", channel: "chat", params: {room: 1}))
    expect(sessions.instance_variable_get(:@items)).to have_key("session-finish")
    expect(hub.added.size).to eq(1)

    allow(channels).to receive(:fetch).with("chat").and_return(Dry::Monads::Failure(:unknown_channel))
    expect { live.close_requested(Mankai::Sockets::CloseCode::GOING_AWAY) }.not_to raise_error

    expect(hub.removed).to include(live)
    expect(sessions.instance_variable_get(:@items)).not_to have_key("session-finish")
    expect(socket.closed?).to be(true)
    expect(instrumenter.events.map(&:first)).to include(:disconnect)
  end

  it "does not send pings during :awaiting_hello even when hello_timeout exceeds heartbeat_interval" do
    slow_hello_limits = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 2,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 1,
      hello_timeout: 30, heartbeat_interval: 5
    )
    connecting = described_class.new(
      id: "session-awaiting", socket: socket, mailbox: SocketsSpecHelpers::Fakes::Mailbox.new,
      request: Rack::Request.new({}), authentication: authentication,
      channels: SocketsSpecHelpers::Fakes::Channels.new(channel), hub: hub, sessions: sessions,
      limits: slow_hello_limits, instrumenter: instrumenter, clock: clock
    )

    clock.advance(15)
    connecting.clock_ticked(clock.call)

    expect(socket.frames).to be_empty
    expect(socket.pings).to eq(0)
    expect(socket.closed?).to be(false)

    clock.advance(15)
    connecting.clock_ticked(clock.call)
    expect(socket.closes.last.code).to eq(Mankai::Sockets::CloseCode::HELLO_TIMEOUT.code)
  end

  it "reports KeyError raised by channel#unsubscribe and still instruments :unsubscribe" do
    failing_channel = Class.new(Mankai::Sockets::Channel) do
      params { required(:room).filled(:integer) }

      def subscribe(subscription)
        Success(streams: [Mankai::Sockets::Stream.of("chat", subscription.params[:room])])
      end

      def unsubscribe(_subscription)
        raise KeyError, "missing room key"
      end
    end.new

    live = described_class.new(
      id: "session-unsub", socket: socket, mailbox: SocketsSpecHelpers::Fakes::Mailbox.new,
      request: Rack::Request.new({}), authentication: authentication,
      channels: SocketsSpecHelpers::Fakes::Channels.new(failing_channel), hub: hub, sessions: sessions,
      limits: limits, instrumenter: instrumenter, clock: clock
    )

    live.text_received(JSON.generate(type: "hello"))
    live.text_received(JSON.generate(type: "subscribe", id: "s1", channel: "chat", params: {room: 1}))
    live.text_received(JSON.generate(type: "unsubscribe", id: "s1"))

    error_event = instrumenter.events.find { |name, _| name == :error }
    expect(error_event).not_to be_nil
    expect(error_event.last[:exception]).to be_a(KeyError)
    expect(instrumenter.events.map(&:first)).to include(:unsubscribe)

    # Unknown subscription id is a no-op with no error and no :unsubscribe event.
    before_count = instrumenter.events.size
    live.text_received(JSON.generate(type: "unsubscribe", id: "nonexistent"))
    expect(instrumenter.events.size).to eq(before_count)

    # Disappeared channel during explicit unsubscribe frame still instruments :unsubscribe cleanly.
    live.text_received(JSON.generate(type: "subscribe", id: "s2", channel: "chat", params: {room: 2}))
    allow(live.instance_variable_get(:@channels)).to receive(:fetch)
      .with("chat").and_return(Dry::Monads::Failure(:unknown_channel))
    expect { live.text_received(JSON.generate(type: "unsubscribe", id: "s2")) }.not_to raise_error
    expect(instrumenter.events.count { |name, _| name == :unsubscribe }).to eq(2)
  end

  it "still removes session, closes socket, and instruments :disconnect when hub.remove raises" do
    live = described_class.new(
      id: "session-hub-boom", socket: socket, mailbox: SocketsSpecHelpers::Fakes::Mailbox.new,
      request: Rack::Request.new({}), authentication: authentication,
      channels: SocketsSpecHelpers::Fakes::Channels.new(channel), hub: hub, sessions: sessions,
      limits: limits, instrumenter: instrumenter, clock: clock
    )

    live.text_received(JSON.generate(type: "hello"))
    allow(hub).to receive(:remove).and_raise(RuntimeError, "backend down")

    expect { live.close_requested(Mankai::Sockets::CloseCode::GOING_AWAY) }
      .to raise_error(RuntimeError, "backend down")
    expect(sessions.instance_variable_get(:@items)).not_to have_key("session-hub-boom")
    expect(socket.closed?).to be(true)
    expect(instrumenter.events.map(&:first)).to include(:disconnect)
  end
end
