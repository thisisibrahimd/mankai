# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Tokens do
  subject(:tokens) { described_class.new(secret: "s" * 32, clock: clock) }

  let(:clock) { SocketsSpecHelpers::FakeClock.new }

  it "issues and verifies a token" do
    token = tokens.issue("user:42")
    expect(tokens.verify(token)).to eq(Dry::Monads::Success("user:42"))
  end

  it "stores non-String subjects such as Integer ids as Strings" do
    token = tokens.issue(42)
    expect(tokens.verify(token)).to eq(Dry::Monads::Success("42"))
  end

  it "refuses a nil or empty subject" do
    expect { tokens.issue(nil) }.to raise_error(ArgumentError)
    expect { tokens.issue("") }.to raise_error(ArgumentError)
  end

  it "rejects a tampered or malformed token" do
    token = tokens.issue("user:42")
    expect(tokens.verify("#{token[0..-2]}x")).to eq(Dry::Monads::Failure(:invalid))
    expect(tokens.verify("garbage")).to eq(Dry::Monads::Failure(:invalid))
    expect(tokens.verify(nil)).to eq(Dry::Monads::Failure(:invalid))
  end

  it "rejects expired tokens" do
    token = tokens.issue("user:42", expires_in: 10)
    clock.advance(11)
    expect(tokens.verify(token)).to eq(Dry::Monads::Failure(:expired))
  end

  it "rejects UTF-16BE, invalid UTF-8, and non-ASCII tokens without raising" do
    token = tokens.issue("user:42")
    expect(tokens.verify(token.encode("UTF-16BE"))).to eq(Dry::Monads::Failure(:invalid))
    expect(tokens.verify("\xFF.sig".dup.force_encoding("UTF-8"))).to eq(Dry::Monads::Failure(:invalid))
    expect(tokens.verify("héllo.sig")).to eq(Dry::Monads::Failure(:invalid))
  end

  it "requires a secret of at least 32 bytes" do
    expect { described_class.new(secret: "short") }.to raise_error(Mankai::Sockets::ConfigurationError)
  end
end
