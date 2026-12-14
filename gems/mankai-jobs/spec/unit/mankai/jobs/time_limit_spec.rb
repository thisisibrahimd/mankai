# frozen_string_literal: true

RSpec.describe Mankai::Jobs::TimeLimit do
  let(:now) { [100.0] }
  let(:clock) { -> { now.first } }

  def advance(seconds) = now[0] += seconds

  context "with a timeout" do
    subject!(:limit) { described_class.new(30, label: "Imports", clock: clock) }

    it "counts down from the start of the run" do
      advance(10)
      expect([limit.seconds, limit.expires_at, limit.remaining, limit.expired?]).to eq([30, 130.0, 20.0, false])
    end

    it "never reports less than nothing left" do
      advance(45)
      expect(limit.remaining).to eq(0)
    end

    it "raises JobTimeoutError from check! once the time is up" do
      advance(29)
      expect { limit.check! }.not_to raise_error

      advance(1)
      expect(limit).to be_expired
      expect { limit.check! }.to raise_error(Mankai::Jobs::JobTimeoutError, "Imports ran longer than its 30s timeout")
    end
  end

  context "without a timeout" do
    subject(:limit) { described_class.new(nil, clock: clock) }

    it "never expires" do
      advance(1_000_000)
      expect([limit.expires_at, limit.remaining, limit.expired?]).to eq([nil, nil, false])
      expect { limit.check! }.not_to raise_error
    end
  end

  it "rejects a timeout that isn't a positive number" do
    expect { described_class.new("soon", label: "Imports") }
      .to raise_error(Mankai::Jobs::ConfigurationError, "Imports timeout must be a positive number of seconds")
    expect { described_class.new(0) }.to raise_error(Mankai::Jobs::ConfigurationError)
  end

  it "is immutable" do
    expect(described_class.new(5)).to be_frozen
  end
end
