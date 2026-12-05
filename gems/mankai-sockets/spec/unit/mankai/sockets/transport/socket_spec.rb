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

  it "writes the handshake and registers with the reactor" do
    socket.start(handler)
    expect(reactor.registrations).to eq([socket])
    socket.flush
    expect(peer.read_nonblock(4096)).to start_with("HTTP/1.1 101")
  ensure
    io.close
  end

  it "reports EOF as code 1006" do
    socket.start(handler)
    io.close
    socket.read_ready
    expect(handler.closed).to include(1006)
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
    expect(handler.closed).to include(1009)
  ensure
    io.close
  end

  it "refuses a slow consumer with 4008" do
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
end
