# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Authentication do
  let(:request) { Rack::Request.new({"rack.session" => {user_id: 7}}) }
  let(:tokens) { Mankai::Sockets::Tokens.new(secret: "s" * 32) }
  let(:authenticator) do
    lambda do |req, subject|
      id = req.session[:user_id]
      id && Mankai::Sockets::Identity.new(key: "user:#{subject || id}", value: id)
    end
  end

  it "passes the cookie identity and the token subject" do
    auth = described_class.new(authenticator: authenticator, tokens: tokens, allow_anonymous: false)
    expect(auth.call(request, nil, "session").value!.key).to eq("user:7")
    token = tokens.issue("user:9")
    expect(auth.call(request, token, "session").value!.key).to eq("user:user:9")
  end

  it "rejects invalid tokens and nil identities" do
    auth = described_class.new(authenticator: authenticator, tokens: tokens, allow_anonymous: false)
    expect(auth.call(request, "bad", "session")).to eq(Dry::Monads::Failure(Mankai::Sockets::CloseCode::UNAUTHORIZED))
    empty = Rack::Request.new({})
    expect(auth.call(empty, nil, "session")).to eq(Dry::Monads::Failure(Mankai::Sockets::CloseCode::UNAUTHORIZED))
  end

  it "rejects a token when no token_secret is configured" do
    auth = described_class.new(authenticator: authenticator, tokens: nil, allow_anonymous: false)
    expect(auth.call(request, "bad", "session")).to eq(Dry::Monads::Failure(Mankai::Sockets::CloseCode::UNAUTHORIZED))
  end

  it "reports authenticator exceptions and closes with 4401" do
    failing = ->(_request, _subject) { raise "boom" }
    auth = described_class.new(authenticator: failing, tokens: tokens, allow_anonymous: false)
    reported = []
    result = auth.call(request, nil, "session") { |exception| reported << exception }
    expect(result).to eq(Dry::Monads::Failure(Mankai::Sockets::CloseCode::UNAUTHORIZED))
    expect(reported.first.message).to eq("boom")
  end

  it "uses an anonymous identity when allowed" do
    auth = described_class.new(authenticator: ->(_r, _s) { nil }, tokens: nil, allow_anonymous: true)
    expect(auth.call(request, nil, "abc").value!.key).to eq("anonymous:abc")
  end

  it "accepts anonymous clients without an authenticator" do
    auth = described_class.new(authenticator: nil, tokens: nil, allow_anonymous: true)
    reported = []
    result = auth.call(request, nil, "abc") { |exception| reported << exception }
    expect(result.value!.key).to eq("anonymous:abc")
    expect(reported).to be_empty
  end

  it "rejects truthy non-Identity authenticator return values with ConfigurationError and 4401" do
    bad_auth = ->(_request, _subject) { {user_id: 7} }
    auth = described_class.new(authenticator: bad_auth, tokens: tokens, allow_anonymous: true)
    reported = []
    result = auth.call(request, nil, "session") { |exception| reported << exception }

    expect(result).to eq(Dry::Monads::Failure(Mankai::Sockets::CloseCode::UNAUTHORIZED))
    expect(reported.first).to be_a(Mankai::Sockets::ConfigurationError)
    expect(reported.first.message).to include("Mankai::Sockets::Identity")
  end
end
