# frozen_string_literal: true

RSpec.describe Mankai::Sockets::OriginPolicy do
  def request(origin, base = "http://localhost:2300")
    env = Rack::MockRequest.env_for("http://localhost:2300/sockets")
    env["HTTP_ORIGIN"] = origin if origin
    req = Rack::Request.new(env)
    allow(req).to receive(:base_url).and_return(base)
    req
  end

  it "allows the same origin, including forwarded headers in base_url" do
    policy = described_class.new(:same_origin)
    expect(policy.allowed?(request("http://localhost:2300"))).to be(true)
    expect(policy.allowed?(request("https://example.com", "https://example.com"))).to be(true)
    expect(policy.allowed?(request("https://evil.com", "https://example.com"))).to be(false)
  end

  it "allows exact origins" do
    policy = described_class.new(["https://example.com", "http://localhost:2300"])
    expect(policy.allowed?(request("https://example.com"))).to be(true)
    expect(policy.allowed?(request("http://localhost:2300"))).to be(true)
    expect(policy.allowed?(request("https://example.com:8443"))).to be(false)
    expect(policy.allowed?(request("http://example.com"))).to be(false)
  end

  it "allows subdomains with a wildcard but not the bare domain" do
    policy = described_class.new(["https://*.example.com"])
    expect(policy.allowed?(request("https://app.example.com"))).to be(true)
    expect(policy.allowed?(request("https://deep.app.example.com"))).to be(true)
    expect(policy.allowed?(request("https://example.com"))).to be(false)
    expect(policy.allowed?(request("https://evil-example.com"))).to be(false)
    expect(policy.allowed?(request("https://example.com.evil.net"))).to be(false)
    expect(policy.allowed?(request("http://app.example.com"))).to be(false)
    expect(policy.allowed?(request("https://app.example.com:8443"))).to be(false)
  end

  it "refuses missing or garbage origins" do
    policy = described_class.new(["https://example.com"])
    expect(policy.allowed?(request(nil))).to be(false)
    expect(policy.allowed?(request("garbage"))).to be(false)
  end

  it "rejects invalid patterns at construction" do
    [/.*/, "*", "https://example.com/path", "https://exa*mple.com", "https://*example.com",
     "ftp://example.com", 42].each do |pattern|
      expect { described_class.new([pattern]) }.to raise_error(Mankai::Sockets::ConfigurationError)
    end
    expect { described_class.new(nil) }.to raise_error(Mankai::Sockets::ConfigurationError)
  end
end
