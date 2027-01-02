# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Record do
  let(:now) { Time.utc(2026, 1, 1, 12) }
  let(:row) do
    {
      id: 7, uuid: "abc", job: "jobs.x", args: '{"n":1}', queue: "default", priority: 3, attempts: 1,
      scheduled_at: nil, enqueued_at: now, metadata: nil,
      concurrency_key: "account/1", concurrency_limit: 1, concurrency_duration: 60, concurrency_on_conflict: "discard",
      unique_key: "jobs.x/1", unique_period: nil
    }
  end

  subject(:record) { described_class.new(row) }

  it "reads columns, treating ones missing from older schemas as nil" do
    expect(record).to have_attributes(id: 7, queue: "default", preserve_finished: nil, output: nil)
  end

  it "knows when it is due and how it handles concurrency" do
    expect(record.due?(now)).to be(true)
    expect(described_class.new(row.merge(scheduled_at: now + 1)).due?(now)).to be(false)
    expect(record).to be_concurrency_limited.and be_discard_on_conflict
    expect(described_class.new(row.merge(concurrency_key: nil)).concurrency_lock).to be_nil
  end

  it "frees its unique key only for statuses that release it" do
    expect(record.unique_release(:succeeded)).to eq(unique_key: nil)
    expect(described_class.new(row.merge(unique_key: nil)).unique_release(:succeeded)).to eq({})
  end

  it "falls back to the backend default for preserve_finished" do
    expect(record.preserve_finished?(true)).to be(true)
    expect(described_class.new(row.merge(preserve_finished: false)).preserve_finished?(true)).to be(false)
  end

  it "builds execution rows and the stored envelope" do
    expect(record.execution_row(now)).to eq(job_id: 7, queue: "default", priority: 3, created_at: now)
    expect(record.to_envelope).to have_attributes(
      id: "abc", args: {"n" => 1}, metadata: {}, concurrency: have_attributes(key: "account/1", on_conflict: :discard),
      unique: have_attributes(key: "jobs.x/1")
    )
  end

  it "freezes itself without mutating the caller's row hash" do
    source = row.dup
    frozen_record = described_class.new(source)

    expect(frozen_record).to be_frozen
    expect(source).not_to be_frozen
    source[:queue] = "mutated"
    expect(frozen_record.queue).to eq("default")
  end

  it "defaults claim_id and process_id to nil and stores explicit immutable claim metadata" do
    expect(record).to have_attributes(claim_id: nil, process_id: nil)

    source = row.dup
    claimed = described_class.new(source, claim_id: 42, process_id: 9)
    expect(claimed).to have_attributes(claim_id: 42, process_id: 9)
    expect(claimed).to be_frozen
    expect(source).not_to be_frozen
  end
end
