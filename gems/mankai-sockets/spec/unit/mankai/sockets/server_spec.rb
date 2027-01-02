# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Server do
  subject(:server) do
    described_class.new(
      backend: backend,
      session_dependencies: Mankai::Sockets::SessionDependencies.new(authentication: nil, channels: nil),
      limits: limits,
      executor_threads: 1,
      logger: nil,
      instrumenter: instrumenter,
      clock: clock
    )
  end

  let(:backend) do
    Class.new do
      attr_reader :published, :starts, :stops, :subscriptions

      def initialize
        @published = []
        @starts = 0
        @stops = 0
        @subscriptions = []
      end

      def publish(stream, payload)
        @published << [stream, payload]
      end

      def subscribe(stream, listener)
        @subscriptions << [stream, listener]
      end

      def unsubscribe(stream, listener)
        @subscriptions.delete([stream, listener])
      end

      def start
        @starts += 1
      end

      def stop
        @stops += 1
      end
    end.new
  end
  let(:instrumenter) { SocketsSpecHelpers::Fakes::Instrumenter.new }
  let(:clock) { SocketsSpecHelpers::FakeClock.new }
  let(:limits) do
    Mankai::Sockets::Limits.new(
      max_frame_size: 1, max_payload_size: 1, max_subscriptions: 1, max_buffered_bytes: 1,
      max_connections_per_identity: 1, hello_timeout: 1, heartbeat_interval: 1
    )
  end

  before do
    allow(Mankai::Sockets::SessionFactory).to receive(:new).and_return(double(call: nil))
    allow(Mankai::Sockets::Transport::Reactor).to receive(:new).and_return(double(stop: nil))
  end

  it "starts nothing before the first adopt" do
    expect(server.running?).to be(false)
    expect(backend.starts).to eq(0)
  end

  it "starts once per process" do
    server.adopt(Object.new, {})
    server.adopt(Object.new, {})
    expect(backend.starts).to eq(1)
  end

  it "publishes disconnect messages without starting" do
    server.disconnect("user:1")
    expect(backend.published).to eq([["mankai.sockets.control", JSON.generate(disconnect: "user:1")]])
  end

  it "stops the backend even on publisher-only processes that never adopted a socket" do
    server.stop
    expect(backend.stops).to eq(1)
    expect(server.running?).to be(false)
  end

  it "stops a running server cleanly and stops only the backend after a fork" do
    executor = instance_double(Mankai::Sockets::Executor, shutdown: nil)
    reactor = instance_double(Mankai::Sockets::Transport::Reactor, stop: nil)
    server.instance_variable_set(:@pid, Process.pid)
    server.instance_variable_set(:@sessions, Mankai::Sockets::Sessions.new)
    server.instance_variable_set(:@executor, executor)
    server.instance_variable_set(:@reactor, reactor)

    server.stop
    expect(executor).to have_received(:shutdown).once
    expect(reactor).to have_received(:stop).once
    expect(backend.stops).to eq(1)
    expect(server.running?).to be(false)

    server.instance_variable_set(:@pid, Process.pid + 99_999)
    server.instance_variable_set(:@sessions, Mankai::Sockets::Sessions.new)
    server.instance_variable_set(:@executor, executor)
    server.instance_variable_set(:@reactor, reactor)
    server.stop
    expect(executor).to have_received(:shutdown).once
    expect(reactor).to have_received(:stop).once
    expect(backend.stops).to eq(2)
    expect(server.running?).to be(false)
  end

  it "releases @mutex before stopping executor, reactor, and backend so running? never deadlocks" do
    running_during_shutdown = nil
    executor = instance_double(Mankai::Sockets::Executor)
    allow(executor).to receive(:shutdown) { running_during_shutdown = server.running? }
    reactor = instance_double(Mankai::Sockets::Transport::Reactor, stop: nil)
    server.instance_variable_set(:@pid, Process.pid)
    server.instance_variable_set(:@sessions, Mankai::Sockets::Sessions.new)
    server.instance_variable_set(:@executor, executor)
    server.instance_variable_set(:@reactor, reactor)

    server.stop
    expect(running_during_shutdown).to be(false)
  end

  it "keeps reactor on_tick safe after detach_owned and still stops reactor and backend if executor raises" do
    captured_on_tick = nil
    reactor = instance_double(Mankai::Sockets::Transport::Reactor, stop: nil)
    allow(Mankai::Sockets::Transport::Reactor).to receive(:new) do |on_tick:, **_kwargs|
      captured_on_tick = on_tick
      reactor
    end

    server.adopt(Object.new, {})
    executor = server.instance_variable_get(:@executor)
    allow(executor).to receive(:shutdown) do |_timeout|
      captured_on_tick.call(clock.now)
      raise "shutdown boom"
    end

    expect { server.stop }.to raise_error(RuntimeError, "shutdown boom")
    expect(reactor).to have_received(:stop).once
    expect(backend.stops).to eq(1)
  end

  it "does not spawn executor or reactor when backend.start fails" do
    allow(backend).to receive(:start).and_raise(RuntimeError, "backend down")
    allow(Mankai::Sockets::Executor).to receive(:new)
    allow(Mankai::Sockets::Transport::Reactor).to receive(:new)

    expect { server.adopt(Object.new, {}) }.to raise_error(RuntimeError, "backend down")
    expect(Mankai::Sockets::Executor).not_to have_received(:new)
    expect(Mankai::Sockets::Transport::Reactor).not_to have_received(:new)
    expect(server.running?).to be(false)
  end

  it "cleans up executor and backend without leaking CONTROL_STREAM when reactor startup fails and remains retry-safe" do
    fake_executor = instance_double(Mankai::Sockets::Executor, shutdown: nil)
    allow(Mankai::Sockets::Executor).to receive(:new).and_return(fake_executor)
    allow(Mankai::Sockets::Transport::Reactor).to receive(:new).and_raise(RuntimeError, "reactor boom")

    expect { server.adopt(Object.new, {}) }.to raise_error(RuntimeError, "reactor boom")
    expect(fake_executor).to have_received(:shutdown).once
    expect(backend.stops).to eq(1)
    expect(backend.subscriptions).to be_empty
    expect(server.running?).to be(false)

    allow(Mankai::Sockets::Transport::Reactor).to receive(:new).and_return(double(stop: nil))
    expect { server.adopt(Object.new, {}) }.not_to raise_error
    expect(server.running?).to be(true)
    expect(backend.subscriptions.count { |name, _| name == Mankai::Sockets::Hub::CONTROL_STREAM }).to eq(1)
  end

  it "does not hold @mutex during backend startup or rollback and ignores post-commit logger errors" do
    running_during_start = nil
    running_during_stop = nil
    allow(backend).to receive(:start) { running_during_start = server.running? }
    allow(backend).to receive(:stop) { running_during_stop = server.running? }
    allow(Mankai::Sockets::Transport::Reactor).to receive(:new).and_raise(RuntimeError, "reactor boom")

    expect { server.adopt(Object.new, {}) }.to raise_error(RuntimeError, "reactor boom")
    expect(running_during_start).to be(false)
    expect(running_during_stop).to be(false)

    failing_logger = Object.new
    failing_logger.define_singleton_method(:info) { |*_args, **_kwargs| raise IOError, "log broken" }
    logged_server = described_class.new(
      backend: backend,
      session_dependencies: Mankai::Sockets::SessionDependencies.new(authentication: nil, channels: nil),
      limits: limits,
      executor_threads: 1,
      logger: failing_logger,
      instrumenter: instrumenter,
      clock: clock
    )
    allow(Mankai::Sockets::Transport::Reactor).to receive(:new).and_return(double(stop: nil))

    expect { logged_server.adopt(Object.new, {}) }.not_to raise_error
    expect(logged_server.running?).to be(true)
    logged_server.stop
  end

  it "rejects non-String, empty, or invalid-encoding identity keys in #disconnect" do
    bad_utf8 = "\xFF".dup.force_encoding("UTF-8")
    utf16 = "user:1".encode("UTF-16BE")
    identity = Mankai::Sockets::Identity.new(key: "user:1", value: 1)

    [nil, "", 42, :user, identity, bad_utf8, utf16].each do |bad|
      expect { server.disconnect(bad) }.to raise_error(ArgumentError, /identity_key/)
    end
    expect(backend.published).to be_empty
  end
end
