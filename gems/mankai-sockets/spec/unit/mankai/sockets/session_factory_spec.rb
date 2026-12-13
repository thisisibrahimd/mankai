# frozen_string_literal: true

require "socket"
require "rack"

RSpec.describe Mankai::Sockets::SessionFactory do
  subject(:factory) do
    described_class.new(
      executor: executor, reactor: reactor, authentication: nil, channels: nil, hub: hub,
      sessions: sessions, limits: limits, instrumenter: SocketsSpecHelpers::Fakes::Instrumenter.new,
      clock: clock
    )
  end

  let(:executor) do
    Class.new do
      def post
        yield
      end
    end.new
  end
  let(:reactor) { double(register: nil, want_write: nil) }
  let(:hub) { SocketsSpecHelpers::Fakes::Hub.new }
  let(:sessions) { Mankai::Sockets::Sessions.new }
  let(:clock) { SocketsSpecHelpers::FakeClock.new }
  let(:limits) do
    Mankai::Sockets::Limits.new(
      max_frame_size: 65_536, max_payload_size: 60_000, max_subscriptions: 10,
      max_buffered_bytes: 1_048_576, max_connections_per_identity: 5,
      hello_timeout: 5, heartbeat_interval: 60
    )
  end
  let(:pair) { UNIXSocket.pair }
  let(:env) do
    Rack::MockRequest.env_for("/sockets", {
      "HTTP_UPGRADE" => "websocket",
      "HTTP_CONNECTION" => "Upgrade",
      "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ==",
      "HTTP_SEC_WEBSOCKET_VERSION" => "13",
      "HTTP_SEC_WEBSOCKET_PROTOCOL" => "mankai.sockets.v1"
    })
  end

  after { pair.each(&:close) }

  def registered
    found = []
    sessions.each { |session| found << session }
    found
  end

  it "registers the session before hello, so the hello timeout reaches it" do
    session = factory.call(pair.first, env)
    expect(registered).to eq([session])

    session.clock_ticked(clock.now + limits.hello_timeout)
    expect(registered).to be_empty
  end
end
