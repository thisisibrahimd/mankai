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

  describe "in thread mode" do
    let(:mode) { :thread }

    after { trimmer.stop }

    it "restarts a trim thread that died" do
      done = Queue.new
      allow(trimmer).to receive(:delete_old).and_wrap_original do |orig|
        result = orig.call
        done << result
        result
      end
      trimmer.start
      trimmer.instance_variable_get(:@thread).kill.join
      trimmer.call
      done.pop
      expect(DB[table].count).to eq(3)
    end

    it "queues one trim at most while another waits" do
      gate = Queue.new
      allow(trimmer).to receive(:delete_old) { gate.pop }
      5.times { trimmer.call }
      expect(trimmer.instance_variable_get(:@queue).size).to be <= 1
      3.times { gate << true }
    end

    it "synchronizes concurrent call and stop safely" do
      trimmer.start
      threads = Array.new(4) { Thread.new { 5.times { trimmer.call } } }
      stopper = Thread.new { 3.times { trimmer.stop } }
      (threads + [stopper]).each(&:join)
      trimmer.stop
      expect(trimmer.instance_variable_get(:@thread)).to be_nil
    end
  end

  it "works in thread mode" do
    threaded = described_class.new(
      db: DB, table: table, retention: 60, batch_size: 5, clock: clock,
      instrumenter: Mankai::Sockets::Instrumenter::NULL, mode: :thread
    )
    done = Queue.new
    allow(threaded).to receive(:delete_old).and_wrap_original do |orig|
      result = orig.call
      done << result
      result
    end
    threaded.start
    threaded.call
    done.pop
    expect(DB[table].count).to eq(2)
  ensure
    threaded&.stop
  end
end
