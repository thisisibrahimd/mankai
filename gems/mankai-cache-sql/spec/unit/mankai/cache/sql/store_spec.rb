# frozen_string_literal: true

RSpec.describe Mankai::Cache::SQL::Store do
  subject(:store) { described_class.new(db: DB, expiry: :inline, clock: clock) }

  let(:clock) { FakeClock.new }

  it_behaves_like "a mankai-cache store", cleanup: false

  it "stores the key, its hash and the entry's size" do
    store.write("books/1", "card", expires_at: nil)
    row = entries.first
    expect(row[:key]).to eq("books/1")
    expect(row[:key_hash]).to eq(Digest::SHA256.digest("books/1").unpack1("q>"))
    expect(row[:byte_size]).to eq(11)
    expect(row[:created_at].to_i).to eq(clock.now.to_i)
  end

  it "overwrites with an upsert, keeping one row per key" do
    store.write("a", "1", expires_at: nil)
    clock.advance(10)
    store.write_multi({"a" => "2", "b" => "3"}, expires_at: nil)
    expect(entries.count).to eq(2)
    expect(store.read("a")).to eq("2")
    expect(entries.where(byte_size: 2).count).to eq(2)
  end

  it "misses when another key has the same hash" do
    store.write("a", "1", expires_at: nil)
    entries.update(key: Sequel.blob("other"))
    expect(store.read("a")).to be_nil
    expect(store.read_multi(["a"])).to eq({})
  end

  it "increments safely from many threads" do
    stores = 4.times.map { described_class.new(db: DB, expiry: :inline) }
    threads = stores.map do |each_store|
      Thread.new { 25.times { each_store.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] } } }
    end
    threads.each(&:join)
    expect(store.read("n")).to eq("100")
  end

  it "works behind a cache" do
    cache = Mankai::Cache.new(store: store, clock: clock)
    expect(cache.fetch(["book", 1], expires_in: 60) { |_key| {title: "Dune"} }).to eq(title: "Dune")
    expect(cache.read(["book", 1])).to eq(title: "Dune")
    expect(cache.increment("views", 3)).to eq(3)
    clock.advance(61)
    expect(cache.read(["book", 1])).to be_nil
  end

  it "rejects unknown expiry modes" do
    expect { described_class.new(db: DB, expiry: :cron) }.to raise_error(Mankai::Cache::ConfigurationError)
  end

  describe "expiry" do
    def fill(store, count, size: 10)
      count.times { |i| store.write("key#{i}", "x" * size, expires_at: nil) }
    end

    it "deletes entries older than max_age, oldest first, every half batch of writes" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_age: 60, expiry_batch_size: 10)
      fill(store, 4)
      clock.advance(61)
      expect(entries.count).to eq(4)

      store.write("new", "x", expires_at: nil)
      expect(entries.select_map(:key)).to eq(["new"])
    end

    it "keeps entries younger than max_age" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_age: 60, expiry_batch_size: 4)
      fill(store, 10)
      expect(entries.count).to eq(10)
    end

    it "deletes the oldest entries while over max_entries, whatever their age" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_entries: 5, expiry_batch_size: 4)
      fill(store, 12)
      expect(entries.count).to be <= 8
      expect(entries.select_map(:key)).to include("key11")
      expect(entries.select_map(:key)).not_to include("key0")
    end

    it "deletes the oldest entries while over max_size" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_size: 500, expiry_batch_size: 4)
      fill(store, 12, size: 96)
      expect(entries.sum(:byte_size)).to be <= 800
    end

    it "keeps everything without limits or max_age" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_age: nil, expiry_batch_size: 2)
      fill(store, 5)
      clock.advance(10**9)
      store.cleanup
      expect(entries.count).to eq(5)
    end

    it "runs in a background thread by default" do
      store = described_class.new(db: DB, clock: clock, max_age: 60, expiry_batch_size: 4)
      fill(store, 2)
      clock.advance(61)
      fill(store, 2)
      store.close
      expect(entries.count).to eq(2)
    end

    it "reports errors from the background thread" do
      errors = []
      store = described_class.new(db: DB, clock: clock, expiry_batch_size: 2, on_error: ->(error) { errors << error })
      allow(store.expiry).to receive(:call).and_raise("boom")
      fill(store, 1)
      store.close
      expect(errors.map(&:message)).to eq(["boom"])
    end
  end
end
