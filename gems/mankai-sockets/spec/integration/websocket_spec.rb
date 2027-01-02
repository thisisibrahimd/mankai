# frozen_string_literal: true

require "puma"
require "socket"
require "websocket/driver"

RSpec.describe "a real websocket" do
  let(:backend) { Mankai::Sockets::Backends::Memory.new }
  let(:instrumenter) { SocketsSpecHelpers::Fakes::Instrumenter.new }
  let(:broadcaster) do
    Mankai::Sockets::Broadcaster.new(backend: backend, max_payload_size: 60_000, instrumenter: instrumenter)
  end
  let(:channel) do
    b = broadcaster
    Class.new(Mankai::Sockets::Channel) do
      params { required(:room).filled(:integer) }

      define_method(:subscribe) do |subscription|
        Success(streams: [Mankai::Sockets::Stream.of("chat", subscription.params[:room])])
      end

      define_method(:receive) do |_subscription, message|
        message.name == "speak" ? b.call(Mankai::Sockets::Stream.of("chat", 1), body: message.data[:body]) : Failure(:unknown_action)
      end
    end.new
  end
  let(:channels) do
    ch = channel
    container = Object.new
    container.define_singleton_method(:key?) { |key| key == "channels.chat" }
    container.define_singleton_method(:[]) { |_key| ch }
    Mankai::Sockets::ChannelMap.new({"chat" => "channels.chat"}, container: container)
  end
  let(:authentication) do
    lambda do |request, _subject|
      id = request.cookies["user"]
      id && Mankai::Sockets::Identity.new(key: "user:#{id}", value: id)
    end
  end
  let(:limits) do
    Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
  end
  let(:server) do
    Mankai::Sockets::Server.new(
      backend: backend,
      session_dependencies: Mankai::Sockets::SessionDependencies.new(
        authentication: Mankai::Sockets::Authentication.new(
          authenticator: authentication, tokens: nil, allow_anonymous: false
        ),
        channels: channels
      ),
      limits: limits,
      executor_threads: 2,
      logger: nil,
      instrumenter: instrumenter,
      clock: -> { Time.now.utc }
    )
  end
  let(:endpoint) do
    Mankai::Sockets::Endpoint.new(
      server: server,
      origin_policy: Mankai::Sockets::OriginPolicy.new(["http://127.0.0.1"]),
      instrumenter: instrumenter
    )
  end

  def wait_for(context = nil)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    until yield
      raise "condition not met: #{context}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end

  it "handshakes, subscribes, acknowledges actions and broadcasts" do
    puma = Puma::Server.new(endpoint)
    puma.add_tcp_listener("127.0.0.1", 0)
    puma.run
    port = puma.connected_ports.first
    socket = TCPSocket.new("127.0.0.1", port)

    client_socket = Object.new
    client_socket.define_singleton_method(:url) { "ws://127.0.0.1:#{port}/sockets" }
    client_socket.define_singleton_method(:write) { |bytes| socket.write(bytes) }
    driver = WebSocket::Driver.client(client_socket, protocols: [Mankai::Sockets::Protocol::SUBPROTOCOL])
    driver.headers["Origin"] = "http://127.0.0.1"
    driver.headers["Cookie"] = "user=7"
    messages = []
    closes = []
    driver.on(:message) { |event| messages << JSON.parse(event.data) }
    driver.on(:close) { |event| closes << event.code }
    driver.start

    pump = lambda do
      chunk = socket.read_nonblock(65_536, exception: false)
      driver.parse(chunk) unless chunk == :wait_readable || chunk.nil?
    end
    wait_for { pump.call; driver.ready_state == 1 }

    driver.text(JSON.generate(type: "hello"))
    wait_for(messages) { pump.call; messages.any? { |message| message["type"] == "welcome" } }

    driver.text(JSON.generate(type: "subscribe", id: "s1", channel: "chat", params: {room: 1}))
    wait_for(messages) { pump.call; messages.any? { |message| message["type"] == "subscribed" } }

    driver.text(JSON.generate(type: "action", id: "s1", name: "speak", data: {body: "hi"}, ref: "r1"))
    wait_for(messages) do
      pump.call
      messages.any? { |message| message["type"] == "message" } &&
        messages.any? { |message| message["type"] == "ack" }
    end
    expect(messages.map { |message| message["type"] }).to include("welcome", "subscribed", "message", "ack")
    expect(messages.find { |message| message["type"] == "message" }["data"]).to eq("body" => "hi")

    server.stop
    wait_for(closes) { pump.call; closes.include?(1001) }
  ensure
    driver&.close
    socket&.close
    puma&.stop
    server&.stop
  end
end
