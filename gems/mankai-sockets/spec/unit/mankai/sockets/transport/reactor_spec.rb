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
    # Without a websocket request the handshake fails, which leaves the socket closing.
    socket.start(Class.new { def socket_closed(_code) = nil }.new)
    peer.close

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    sleep 0.01 until io.closed? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    sleep 0.2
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
    io.close
  end
end
