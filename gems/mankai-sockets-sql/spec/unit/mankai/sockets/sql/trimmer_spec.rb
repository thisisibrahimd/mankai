# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Trimmer do
  subject(:trimmer) do
    described_class.new(
      db: DB, table: table, retention: 60, batch_size: 2, clock: clock,
      instrumenter: Mankai::Sockets::Instrumenter::NULL, mode: mode
    )
  end

  let(:table) { Mankai::Sockets::SQL::Backend::DEFAULT_TABLE }
  let(:clock) { SQLSocketsSpecHelpers::FakeClock.new }
  let(:mode) { :inline }

  before do
    DB[table].delete
    5.times do |i|
      DB[table].insert(
        stream_hash: 1, stream: "chat", payload: "{}",
        created_at: i.even? ? clock.call - 120 : clock.call
      )
    end
  end

  it "deletes only old rows, oldest first, in batches" do
    expect(trimmer.delete_old).to eq(2)
    expect(DB[table].count).to eq(3)
    expect(trimmer.delete_old).to eq(1)
    expect(DB[table].count).to eq(2)
  end

  it "works in thread mode" do
    threaded = described_class.new(
      db: DB, table: table, retention: 60, batch_size: 5, clock: clock,
      instrumenter: Mankai::Sockets::Instrumenter::NULL, mode: :thread
    )
    threaded.start
    threaded.call
    sleep 0.1
    expect(DB[table].count).to eq(2)
  ensure
    threaded&.stop
  end
end
