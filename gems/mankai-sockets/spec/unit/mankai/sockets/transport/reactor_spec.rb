# frozen_string_literal: true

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
    reactor.register(fake)
    expect(calls.pop).to eq(:read)
    expect(ticks.pop).to eq(clock.now)
  ensure
    reactor.stop
    io.close
  end
end
