# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Outcome do
  let(:at) { Time.utc(2026, 1, 1) }
  let(:envelope) do
    Mankai::Jobs::Envelope.new(
      id: "id", job: "jobs.test", args: {}, queue: "default", priority: 0,
      scheduled_at: nil, attempts: 0, enqueued_at: at, concurrency: nil
    )
  end

  it "uses up an attempt only for a failed retry" do
    failed = described_class.retry(envelope, nil, at: at)
    interrupted = described_class.retry(envelope, nil, at: at, reason: :interrupted)
    snoozed = described_class.retry(envelope, nil, at: at, reason: :snoozed)

    expect([failed, interrupted, snoozed].map(&:counts_attempt?)).to eq([true, false, false])
    expect([failed, interrupted, snoozed].map(&:snoozed?)).to eq([false, false, true])
    expect(described_class.failed(envelope, nil)).to have_attributes(retry_reason: nil, counts_attempt?: true)
  end

  it "rejects an unknown retry reason" do
    expect { described_class.retry(envelope, nil, at: at, reason: :later) }
      .to raise_error(ArgumentError, /retry_reason must be one of/)
  end
end
