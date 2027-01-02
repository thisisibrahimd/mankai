# frozen_string_literal: true

require "socket"

RSpec.describe Mankai::Sockets::Transport::Reactor do
  let(:ticks) { Queue.new }
  let(:clock) { SocketsSpecHelpers::FakeClock.new }
  let(:reactor) { described_class.new(on_tick: ->(now) { ticks << now }, clock: clock, on_error: ->(_e) {}) }

  it "stops its thread" do
    thread = reactor.instance_variable_get(:@thread)
    reactor.stop
    expect(thread).not_to be_alive
  end

  it "ticks with the clock value" do
    reactor
    expect(ticks.pop).to eq(clock.now)
  ensure
    reactor.stop
  end

  it "closes a closing socket when its peer goes away, without spinning" do
    limits = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    io, peer = UNIXSocket.pair
    reads = 0
    socket = Mankai::Sockets::Transport::Socket.new(io: io, env: {}, reactor: reactor, limits: limits)
    socket.define_singleton_method(:read_ready) do
      reads += 1
      super()
    end
    closed = Queue.new
    # Without a websocket request the handshake fails, which leaves the socket closing.
    socket.start(Class.new { define_method(:socket_closed) { |_code| closed << true } }.new)
    peer.close

    expect(closed.pop(timeout: 2)).to be(true)
    2.times { expect(ticks.pop(timeout: 2)).to eq(clock.now) }
    expect(io).to be_closed
    expect(reads).to be <= 2
  ensure
    reactor.stop
    io.close unless io.closed?
  end

  it "continues after an error in one socket" do
    calls = Queue.new
    reader, writer = IO.pipe
    writer.write("x")
    io = reader
    fake = Object.new
    fake.define_singleton_method(:io) { io }
    fake.define_singleton_method(:read_ready) { calls << :read; raise "boom" }
    fake.define_singleton_method(:flush) {}
    fake.define_singleton_method(:buffered?) { false }
    fake.define_singleton_method(:closed?) { false }
    fake.define_singleton_method(:settle) { |_now| }
    reactor.register(fake)
    expect(calls.pop).to eq(:read)
    expect(ticks.pop).to eq(clock.now)
  ensure
    reactor.stop
    io.close unless io.closed?
    writer.close unless writer.closed?
  end

  it "flushes queued close frames and closes remaining open sockets on stop" do
    limits = Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
    io, peer = UNIXSocket.pair
    client_events = []
    client_io = Class.new do
      attr_reader :key

      def initialize(sock)
        @sock = sock
      end

      def url
        "ws://example.test/sockets"
      end

      def write(bytes)
        if @key
          @sock.write(bytes)
        else
          @key = bytes[/^Sec-WebSocket-Key: (\S+)/i, 1]
        end
      rescue IOError, SystemCallError
        nil
      end
    end.new(peer)
    client = WebSocket::Driver.client(client_io, protocols: ["mankai.sockets.v1"])
    client.on(:open) { client_events << :open }
    client.on(:close) { |event| client_events << [:close, event.code] }
    client.start

    env = Rack::MockRequest.env_for("/sockets", {
      "HTTP_UPGRADE" => "websocket",
      "HTTP_CONNECTION" => "Upgrade",
      "HTTP_SEC_WEBSOCKET_KEY" => client_io.key,
      "HTTP_SEC_WEBSOCKET_VERSION" => "13",
      "HTTP_SEC_WEBSOCKET_PROTOCOL" => "mankai.sockets.v1"
    })
    socket = Mankai::Sockets::Transport::Socket.new(io: io, env: env, reactor: reactor, limits: limits)
    socket.start(Class.new { def socket_closed(_code); end }.new)

    # Wait for handshake response and complete client open.
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    until client_events.include?(:open)
      raise "handshake timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      data = peer.read_nonblock(4096, exception: false)
      client.parse(data) if data.is_a?(String)
    end

    socket.close(Mankai::Sockets::CloseCode::GOING_AWAY)
    reactor.stop

    expect(socket).to be_closed
    expect(io).to be_closed

    # Peer must receive the flushed 1001 going away frame.
    loop do
      data = peer.read_nonblock(4096, exception: false)
      break if data.nil? || data == :wait_readable

      client.parse(data)
    end
    expect(client_events).to include([:close, 1001])
  ensure
    reactor.stop
    io&.close unless io&.closed?
    peer&.close unless peer&.closed?
  end

  it "closes open non-closing monitored sockets on stop even when readable" do
    io, peer = UNIXSocket.pair
    peer.write("unread-bytes")
    fake = Object.new
    fake.define_singleton_method(:io) { io }
    fake.define_singleton_method(:drain_outbound) {}
    fake.define_singleton_method(:read_ready) {}
    fake.define_singleton_method(:flush) {}
    fake.define_singleton_method(:buffered?) { false }
    fake.define_singleton_method(:closed?) { io.closed? }
    fake.define_singleton_method(:settle) { |_now| }

    reactor.register(fake)
    reactor.stop

    expect(io).to be_closed
  ensure
    io&.close unless io&.closed?
    peer&.close unless peer&.closed?
  end

  it "ignores want_write and closes newly registered sockets after stop without raising IOError" do
    reactor.stop

    io, peer = UNIXSocket.pair
    fake = Object.new
    fake.define_singleton_method(:io) { io }

    expect { reactor.want_write(fake) }.not_to raise_error
    expect { reactor.register(fake) }.not_to raise_error
    expect(io).to be_closed
  ensure
    io&.close unless io&.closed?
    peer&.close unless peer&.closed?
  end

  it "pauses and resumes :r interest according to socket.read_paused?" do
    io, peer = UNIXSocket.pair
    pause_mutex = Mutex.new
    paused = true
    reads = Queue.new
    settled = Queue.new
    fake = Object.new
    fake.define_singleton_method(:io) { io }
    fake.define_singleton_method(:drain_outbound) {}
    fake.define_singleton_method(:read_ready) { reads << io.read_nonblock(16, exception: false) }
    fake.define_singleton_method(:flush) {}
    fake.define_singleton_method(:buffered?) { false }
    fake.define_singleton_method(:closed?) { io.closed? }
    fake.define_singleton_method(:read_paused?) { pause_mutex.synchronize { paused } }
    fake.define_singleton_method(:settle) { |_now| settled << true }

    peer.write("ping")
    reactor.register(fake)
    expect(settled.pop(timeout: 2)).to be(true)
    reactor.want_write(fake)
    expect(settled.pop(timeout: 2)).to be(true)
    expect(reads).to be_empty

    pause_mutex.synchronize { paused = false }
    reactor.want_write(fake)
    expect(reads.pop(timeout: 2)).to eq("ping")
  ensure
    reactor.stop
    io&.close unless io&.closed?
    peer&.close unless peer&.closed?
  end

  it "closes a paused monitored socket on stop" do
    io, peer = UNIXSocket.pair
    settled = Queue.new
    fake = Object.new
    fake.define_singleton_method(:io) { io }
    fake.define_singleton_method(:drain_outbound) {}
    fake.define_singleton_method(:read_ready) {}
    fake.define_singleton_method(:flush) {}
    fake.define_singleton_method(:buffered?) { false }
    fake.define_singleton_method(:closed?) { io.closed? }
    fake.define_singleton_method(:read_paused?) { true }
    fake.define_singleton_method(:settle) { |_now| settled << true }

    reactor.register(fake)
    expect(settled.pop(timeout: 2)).to be(true)
    reactor.stop

    expect(io).to be_closed
  ensure
    io&.close unless io&.closed?
    peer&.close unless peer&.closed?
  end
end
