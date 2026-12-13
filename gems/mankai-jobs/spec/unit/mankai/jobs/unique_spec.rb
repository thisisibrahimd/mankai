# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Unique::Locks do
  subject(:locks) { described_class.new }

  let(:envelope) do
    Mankai::Jobs::Envelope.new(
      id: "a", job: "jobs.x", args: {}, queue: "default", priority: 0, scheduled_at: nil, attempts: 0,
      enqueued_at: Time.utc(2026), concurrency: nil, unique: Mankai::Jobs::Unique::Lock.new(key: "k", period: nil)
    )
  end
  let(:other) { envelope.with(id: "b") }

  def outcome(status)
    Mankai::Jobs::Outcome.new(status: status, envelope: envelope, retry_at: (Time.utc(2026) if status == :retry))
  end

  it "keeps the key through a retry, and frees it when the job ends" do
    locks.acquire(envelope)
    locks.finish(envelope, outcome(:retry))
    expect(locks.acquire(other)).to be_a(Mankai::Jobs::Unique::Duplicate)

    locks.finish(envelope, outcome(:succeeded))
    expect(locks.acquire(other)).to be_nil
  end

  it "frees the key on a retry that will not run" do
    locks.acquire(envelope)
    locks.finish(envelope, outcome(:retry), retries: false)
    expect(locks.acquire(other)).to be_nil
  end

  describe "with a period" do
    subject(:locks) { described_class.new(clock: -> { now }) }

    let(:now) { Time.utc(2026, 1, 1, 0, 30) }
    let(:envelope) { super().with(enqueued_at: now, unique: Mankai::Jobs::Unique::Lock.new(key: "k", period: 3600)) }

    it "keeps a succeeded job's key until its period ends, then drops it" do
      locks.acquire(envelope)
      locks.finish(envelope, outcome(:succeeded))
      expect(locks.acquire(other)).to be_a(Mankai::Jobs::Unique::Duplicate)
      expect(locks.size).to eq(1)

      allow(self).to receive(:now).and_return(Time.utc(2026, 1, 1, 1))
      expect(locks.size).to eq(0)
      expect(locks.acquire(other)).to be_nil
    end

    it "frees the key at once when the job fails" do
      locks.acquire(envelope)
      locks.finish(envelope, outcome(:failed))
      expect(locks.size).to eq(0)
    end
  end
end
