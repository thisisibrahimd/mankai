# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Listener do
  subject(:listener) do
    described_class.new(
      db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
      on_message: ->(broadcast) { received << broadcast }, polling_interval: 0.01,
      batch_size: 10, silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL
    )
  end

  let(:table) { Mankai::Sockets::SQL::Backend::DEFAULT_TABLE }
  let(:names) { {Mankai::Sockets::SQL::Backend.stream_hash("chat:1") => "chat:1"} }
  let(:hashes) { [Mankai::Sockets::SQL::Backend.stream_hash("chat:1")] }
  let(:received) { [] }
  let(:ticks) { Queue.new }

  before do
    DB[table].delete
    allow(listener).to receive(:tick).and_wrap_original do |original, *args|
      original.call(*args)
    ensure
      ticks << true
    end
  end

  def wait_ticks(count = 2)
    ticks.clear
    count.times { expect(ticks.pop(timeout: 2)).to be(true) }
  end

  it "stays idle when no streams are watched" do
    hashes.clear
    listener.start
    wait_ticks
    expect(received).to be_empty
  ensure
    listener.stop
  end

  it "polls only the subscribed hashes and delivers rows in id order" do
    listener.start
    id = DB[table].insert(
      stream_hash: hashes.first, stream: "chat:1", payload: "{}", created_at: Time.now.utc
    )
    DB[table].insert(
      stream_hash: 99_999, stream: "other", payload: "{}", created_at: Time.now.utc
    )
    wait_ticks
    expect(received.map(&:id)).to eq([id])
  ensure
    listener.stop
  end

  def insert(stream)
    DB[table].insert(
      stream_hash: Mankai::Sockets::SQL::Backend.stream_hash(stream), stream: stream, payload: "{}",
      created_at: Time.now.utc
    )
  end

  it "does not replay messages published before a stream was watched" do
    names[Mankai::Sockets::SQL::Backend.stream_hash("chat:2")] = "chat:2"
    hashes.clear
    listener.start
    wait_ticks
    insert("chat:1")
    wait_ticks
    hashes << Mankai::Sockets::SQL::Backend.stream_hash("chat:1")
    wait_ticks
    expect(received).to be_empty

    insert("chat:2")
    wait_ticks
    hashes << Mankai::Sockets::SQL::Backend.stream_hash("chat:2")
    fresh = [insert("chat:1"), insert("chat:2")]
    wait_ticks
    expect(received.map(&:id)).to eq(fresh)
  ensure
    listener.stop
  end

  it "delivers a message published right after a stream starts being watched" do
    hashes.clear
    listener.start
    wait_ticks
    hashes << Mankai::Sockets::SQL::Backend.stream_hash("chat:1")
    id = insert("chat:1")
    wait_ticks
    expect(received.map(&:id)).to eq([id])
  ensure
    listener.stop
  end

  it "keeps polling after an error" do
    errors = Queue.new
    broken = Object.new
    dataset = Object.new
    dataset.define_singleton_method(:get) { |_expr| 0 }
    dataset.define_singleton_method(:where) { |*_args| raise Sequel::Error, "temporary" }
    broken.define_singleton_method(:[]) { |_table| dataset }
    failing = described_class.new(
      db: broken, table: table, hashes: -> { hashes }, streams: ->(_hash) { nil },
      on_message: ->(_broadcast) {}, polling_interval: 0.01, batch_size: 10,
      silence_polling: true,
      instrumenter: Object.new.tap { |obj| obj.define_singleton_method(:instrument) { |*args| errors << args } }
    )
    failing.start
    expect(errors.pop(timeout: 2)).not_to be_nil
    expect(failing.instance_variable_get(:@thread)).to be_alive
  ensure
    failing.stop
  end

  describe "late commits" do
    # Ticks are driven by hand with a fake monotonic clock. A row inserted with a lower id after
    # a higher one has been delivered stands for a transaction that committed late.
    subject(:late) do
      described_class.new(
        db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
        on_message: ->(broadcast) { received << broadcast }, polling_interval: 0.01,
        batch_size: batch_size, silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL,
        late_commit_window: 5, monotonic: -> { clock[0] }
      )
    end

    let(:clock) { [0.0] }
    let(:batch_size) { 10 }

    def row(id)
      DB[table].insert(
        id: id, stream_hash: hashes.first, stream: "chat:1", payload: "{}", created_at: Time.now.utc
      )
    end

    def tick(advance = 0)
      clock[0] += advance
      late.send(:tick)
    end

    before { late.send(:reset, 0) }

    it "delivers a row that commits after a higher id was delivered, once" do
      row(10)
      tick
      row(5)
      tick(1)
      tick(1)
      expect(received.map(&:id)).to eq([10, 5])
    end

    it "doesn't deliver a row that commits after the window has passed" do
      row(10)
      tick
      tick(6)
      row(5)
      tick(1)
      expect(received.map(&:id)).to eq([10])
    end

    it "forgets delivered ids once the window has passed" do
      row(10)
      tick
      expect(late.instance_variable_get(:@delivered)).to include(10)
      tick(6)
      tick(1)
      expect(late.instance_variable_get(:@delivered)).to be_empty
    end

    context "with more new rows than batch_size" do
      let(:batch_size) { 2 }

      it "fetches the rest on later polls, even after the window has passed" do
        [1, 2, 3, 4, 5].each { |id| row(id) }
        tick
        tick(6)
        tick(6)
        expect(received.map(&:id)).to eq([1, 2, 3, 4, 5])
      end
    end
  end
end
