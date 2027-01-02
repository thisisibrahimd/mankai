# frozen_string_literal: true

require "socket"
require "rack"

RSpec.describe Mankai::Sockets::Transport::Socket do
  subject(:socket) { described_class.new(io: io, env: env, reactor: reactor, limits: limits) }

  let(:pair) { UNIXSocket.pair }
  let(:io) { pair.first }
  let(:peer) { pair.last }
  let(:reactor) do
    Class.new do
      attr_reader :registrations, :writes

      def initialize
        @registrations = []
        @writes = []
      end

      def register(socket)
        @registrations << socket
      end

      def want_write(socket)
        @writes << socket
      end
    end.new
  end
  let(:limits) do
    Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
  end
  let(:env) do
    Rack::MockRequest.env_for("/sockets", {
      "HTTP_UPGRADE" => "websocket",
      "HTTP_CONNECTION" => "Upgrade",
      "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ==",
      "HTTP_SEC_WEBSOCKET_VERSION" => "13",
      "HTTP_SEC_WEBSOCKET_PROTOCOL" => "mankai.sockets.v1"
    })
  end
  let(:handler) do
    Class.new do
      attr_reader :closed

      def initialize
        @closed = []
      end

      def socket_closed(code)
        @closed << code
      end
    end.new
  end

  # The peer end of the pair, driven by a real client driver. Its first write is the
  # handshake request, which the server socket gets through the Rack env instead.
  let(:client_io) do
    Class.new do
      attr_reader :key

      def initialize(io)
        @io = io
      end

      def url
        "ws://example.test/sockets"
      end

      def write(bytes)
        return @io.write(bytes) if @key

        @key = bytes[/^Sec-WebSocket-Key: (\S+)/i, 1]
      end
    end.new(peer)
  end
  let(:client_events) { [] }
  let(:client) do
    WebSocket::Driver.client(client_io, protocols: ["mankai.sockets.v1"]).tap do |driver|
      driver.on(:open) { client_events << :open }
      driver.on(:close) { |event| client_events << [:close, event.code] }
    end
  end

  # Completes the handshake and returns the server socket.
  def open_socket(socket_limits = limits)
    client.start
    env["HTTP_SEC_WEBSOCKET_KEY"] = client_io.key
    server = described_class.new(io: io, env: env, reactor: reactor, limits: socket_limits)
    server.start(handler)
    server.flush
    pump
    raise "handshake failed: #{client_events.inspect}" unless client_events == [:open]

    server
  end

  # Feeds what the server wrote to the client; returns false once the server shut its side.
  def pump
    loop do
      data = peer.read_nonblock(65_536, exception: false)
      return false if data.nil?
      return true if data == :wait_readable

      client.parse(data)
    end
  end

  it "writes the handshake and registers with the reactor" do
    socket.start(handler)
    expect(reactor.registrations).to eq([socket])
    socket.flush
    expect(peer.read_nonblock(4096)).to start_with("HTTP/1.1 101")
  ensure
    io.close
  end

  it "reports EOF as code 1006 and closes the IO" do
    server = open_socket
    peer.close
    server.read_ready
    expect(handler.closed).to eq([1006])
    expect(server).to be_closed
    expect(io).to be_closed
  end

  it "shuts its write side after a server close, then closes when the peer closes" do
    server = open_socket
    server.close(Mankai::Sockets::CloseCode::IDLE)
    server.flush
    server.settle(0.0)
    expect(pump).to be(false)
    expect(client_events).to eq([:open, [:close, 4000]])
    expect(server).not_to be_closed

    server.read_ready # the client's close reply
    expect(handler.closed).to eq([4000])
    peer.close
    server.read_ready
    expect(server).to be_closed
    expect(handler.closed).to eq([4000])
  end

  it "closes a closing socket after CLOSE_TIMEOUT when the peer never closes" do
    server = open_socket
    server.close(Mankai::Sockets::CloseCode::IDLE)
    server.flush
    server.settle(10.0)
    server.settle(10.0 + described_class::CLOSE_TIMEOUT - 0.1)
    expect(server).not_to be_closed
    server.settle(10.0 + described_class::CLOSE_TIMEOUT)
    expect(server).to be_closed
  ensure
    peer.close
  end

  it "closes the IO when a write fails" do
    server = open_socket
    peer.close
    server.send_text("{}")
    server.flush
    expect(server).to be_closed
    expect(handler.closed).to eq([1006])
  end

  it "closes oversized frames with 1009" do
    small = Mankai::Sockets::Limits.new(
      max_frame_size: 20, max_payload_size: 20, max_subscriptions: 10,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    server = described_class.new(io: io, env: env, reactor: reactor, limits: small)
    server.start(handler)

    written = []
    client_io = Object.new
    client_io.define_singleton_method(:url) { "ws://example.test/sockets" }
    client_io.define_singleton_method(:write) { |bytes| written << bytes }
    client = WebSocket::Driver.client(client_io)
    client.start
    client.text("x" * 100)

    server.instance_variable_get(:@driver).parse(written.join)
    expect(handler.closed).to eq([1009])
  ensure
    io.close
  end

  it "tells the handler and the client about a slow consumer on an open connection" do
    small = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 300, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    server = open_socket(small)
    server.send_text("x" * 400)
    server.send_text("y" * 4000)
    server.drain_outbound
    expect(handler.closed).to eq([4008])
    expect(server).to be_buffered
    server.flush
    server.settle(0.0)
    expect(pump).to be(false)
    expect(client_events).to eq([:open, [:close, 4008]])
  ensure
    peer.close
  end

  it "closes a stalled slow consumer and clears buffered bytes after CLOSE_TIMEOUT" do
    small = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 300, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    server = open_socket(small)
    server.send_text("x" * 200)
    server.send_text("y" * 400)
    server.drain_outbound
    expect(handler.closed).to eq([4008])
    expect(server).to be_buffered

    # Peer stops reading so the buffer never flushes.
    server.settle(10.0)
    server.settle(10.0 + described_class::CLOSE_TIMEOUT - 0.1)
    expect(server).not_to be_closed
    expect(io).not_to be_closed

    server.settle(10.0 + described_class::CLOSE_TIMEOUT)
    expect(server).to be_closed
    expect(io).to be_closed
    expect(server).not_to be_buffered
  ensure
    peer.close
  end

  it "caps total close time to CLOSE_TIMEOUT even if a stalled peer drains mid-window" do
    server = open_socket
    server.close(Mankai::Sockets::CloseCode::IDLE)
    server.drain_outbound
    expect(server).to be_buffered

    server.settle(10.0)
    expect(server).not_to be_closed

    # Peer reads after 3s, letting buffer flush and write side shut down, then stalls.
    server.flush
    server.settle(13.0)
    expect(server).not_to be_closed
    expect(pump).to be(false)

    server.settle(10.0 + described_class::CLOSE_TIMEOUT - 0.1)
    expect(server).not_to be_closed

    server.settle(10.0 + described_class::CLOSE_TIMEOUT)
    expect(server).to be_closed
    expect(io).to be_closed
  ensure
    peer.close
  end

  it "refuses a slow consumer with 4008 before the handshake completes" do
    small = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 10, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    slow = described_class.new(io: io, env: {}, reactor: reactor, limits: small)
    slow.start(handler)
    slow.write("x" * 100)
    expect(handler.closed).to include(4008)
  ensure
    io.close
  end

  it "confines @driver access to reactor operations so send_text never races with read_ready" do
    overlap = false
    in_driver = false
    check_mutex = Mutex.new
    entered = Queue.new
    release = Queue.new

    fake_driver = Object.new
    fake_driver.define_singleton_method(:parse) do |_chunk|
      check_mutex.synchronize { in_driver = true }
      entered << :in_parse
      release.pop
      check_mutex.synchronize { in_driver = false }
    end
    fake_driver.define_singleton_method(:text) do |_json|
      check_mutex.synchronize { overlap = true if in_driver }
    end

    r_io, w_io = IO.pipe
    sock = described_class.new(io: r_io, env: env, reactor: reactor, limits: limits)
    sock.instance_variable_set(:@driver, fake_driver)

    w_io.write("hello")
    reactor_thread = Thread.new { sock.read_ready }
    entered.pop
    executor_thread = Thread.new { sock.send_text('{"type":"ping"}') }
    executor_thread.join
    release << :go
    reactor_thread.join

    expect(overlap).to be(false)
    expect(reactor.writes).to include(sock)
  ensure
    r_io&.close
    w_io&.close
    io.close
    peer.close
  end

  it "counts queued @outbound bytes toward max_buffered_bytes before drain_outbound runs" do
    small = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 304, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    server = open_socket(small)

    server.send_text("a" * 150)
    server.send_text("b" * 150)
    expect(handler.closed).to be_empty
    expect(server.instance_variable_get(:@outbound_bytes)).to eq(304)

    server.send_text("")
    expect(handler.closed).to eq([4008])
    expect(server.instance_variable_get(:@outbound_bytes)).to eq(0)

    server.drain_outbound
    server.flush
    server.settle(0.0)
    expect(pump).to be(false)
    expect(client_events).to eq([:open, [:close, 4008]])
  ensure
    peer.close
  end

  it "skips reading from IO while its handler reports read_paused?" do
    paused = true
    pausing_handler = Object.new
    pausing_handler.define_singleton_method(:read_paused?) { paused }
    pausing_handler.define_singleton_method(:text_received) { |_data| nil }
    pausing_handler.define_singleton_method(:socket_closed) { |_code| nil }

    server = described_class.new(io: io, env: env, reactor: reactor, limits: limits)
    server.start(pausing_handler)
    peer.write("unread-bytes")

    server.read_ready
    expect(io.read_nonblock(12, exception: false)).to eq("unread-bytes")
  ensure
    io.close
    peer.close
  end

  it "calls write_nonblock outside @mutex during flush so concurrent queries do not deadlock" do
    locked_during_write = nil
    buffered_during_write = nil
    written = +"".b
    custom_io = Object.new
    server = described_class.new(io: custom_io, env: env, reactor: reactor, limits: limits)
    custom_io.define_singleton_method(:write_nonblock) do |chunk, exception: true|
      locked_during_write = server.instance_variable_get(:@mutex).locked?
      buffered_during_write = server.buffered?
      written << chunk.byteslice(0, 4)
      4
    end
    custom_io.define_singleton_method(:close) { nil }
    custom_io.define_singleton_method(:closed?) { false }

    server.start(handler)
    server.drain_outbound
    server.instance_variable_get(:@buffer).clear
    server.write("hello world".b)
    server.flush

    expect(locked_during_write).to be(false)
    expect(buffered_during_write).to be(true)
    expect(written).to eq("hell".b)
    expect(server.instance_variable_get(:@buffer)).to eq("o world".b)
  end
end
