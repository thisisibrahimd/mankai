# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Endpoint do
  subject(:endpoint) do
    described_class.new(server: server, origin_policy: origin_policy, instrumenter: instrumenter)
  end

  let(:server) { double(adopt: nil) }
  let(:instrumenter) { SocketsSpecHelpers::Fakes::Instrumenter.new }
  let(:origin_policy) { Mankai::Sockets::OriginPolicy.new(["https://example.com"]) }

  def env(headers = {})
    Rack::MockRequest.env_for("/sockets", {
      "HTTP_UPGRADE" => "websocket",
      "HTTP_CONNECTION" => "Upgrade",
      "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ==",
      "HTTP_SEC_WEBSOCKET_VERSION" => "13",
      "HTTP_ORIGIN" => "https://example.com",
      "HTTP_SEC_WEBSOCKET_PROTOCOL" => "mankai.sockets.v1"
    }.merge(headers))
  end

  it "returns 426 for a non-websocket request" do
    response = endpoint.call(Rack::MockRequest.env_for("/sockets"))
    expect(response.first).to eq(426)
  end

  it "returns 403 for a refused origin and emits a reject event" do
    response = endpoint.call(env("HTTP_ORIGIN" => "https://evil.com"))
    expect(response.first).to eq(403)
    expect(instrumenter.events.first[1][:reason]).to eq(:origin)
  end

  it "returns 400 without the subprotocol" do
    response = endpoint.call(env("HTTP_SEC_WEBSOCKET_PROTOCOL" => "other"))
    expect(response.first).to eq(400)
  end

  it "returns 501 when the server does not support full hijack" do
    expect(endpoint.call(env).first).to eq(501)
  end

  it "adopts a hijacked socket and returns the hijack response" do
    io = StringIO.new
    request_env = env("rack.hijack?" => true, "rack.hijack" => -> { io })
    allow(server).to receive(:adopt)
    expect(endpoint.call(request_env)).to eq([-1, {}, []])
    expect(server).to have_received(:adopt).with(io, request_env)
  end

  it "closes the hijacked IO when server.adopt raises" do
    io = StringIO.new
    request_env = env("rack.hijack?" => true, "rack.hijack" => -> { io })
    allow(server).to receive(:adopt).and_raise(RuntimeError, "adopt failed")

    expect { endpoint.call(request_env) }.to raise_error(RuntimeError, "adopt failed")
    expect(io).to be_closed
  end

  it "preserves the server.adopt exception if closing the hijacked IO raises IOError" do
    io = Object.new
    io.define_singleton_method(:closed?) { false }
    io.define_singleton_method(:close) { raise IOError, "already closed" }
    request_env = env("rack.hijack?" => true, "rack.hijack" => -> { io })
    allow(server).to receive(:adopt).and_raise(RuntimeError, "adopt failed")

    expect { endpoint.call(request_env) }.to raise_error(RuntimeError, "adopt failed")
  end
end
