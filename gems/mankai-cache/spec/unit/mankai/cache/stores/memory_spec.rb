# frozen_string_literal: true

RSpec.describe Mankai::Cache::Stores::Memory do
  subject(:store) { described_class.new }

  it_behaves_like "a mankai-cache store"

  it "evicts the least recently used entries down to three quarters of its size" do
    # Each entry costs 224 bytes: a 4-byte key, 100 bytes of data and the overhead.
    store = described_class.new(size: 2000)
    7.times { |i| store.write("key#{i}", "x" * 100, expires_at: nil) }
    store.read("key0")
    store.write("key7", "x" * 100, expires_at: nil)
    expect(store.count).to eq(8)

    store.write("key8", "x" * 100, expires_at: nil)

    expect(store.bytes).to eq(6 * 224)
    expect(%w[key1 key2 key3].map { |key| store.read(key) }).to all(be_nil)
    expect(%w[key0 key4 key8].map { |key| store.read(key) }).to all(eq("x" * 100))
  end

  it "keeps its own copy of the data" do
    data = +"value"
    store.write("a", data, expires_at: nil)
    data << " changed"
    expect(store.read("a")).to eq("value")
    expect(store.read("a")).to be_frozen
  end

  it "tracks the bytes it holds" do
    store.write("a", "1", expires_at: nil)
    store.write("a", "22", expires_at: nil)
    store.delete("a")
    expect(store.bytes).to eq(0)
    expect(store.count).to eq(0)
  end

  it "increments safely from many threads" do
    threads = Array.new(8) do
      Thread.new { 100.times { store.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] } } }
    end
    threads.each(&:join)
    expect(store.read("n")).to eq("800")
  end

  it "validates that size is a positive Integer" do
    [0, -100, 1.5, "1024", nil].each do |bad|
      expect { described_class.new(size: bad) }.to raise_error(ArgumentError, /size/)
    end
  end

  it "skips entries larger than size without wiping existing entries, while removing stale values for that key" do
    store = described_class.new(size: 500)
    store.write("keep", "a" * 50, expires_at: nil)
    store.write("big", "old", expires_at: nil)

    expect(store.write("big", "x" * 500, expires_at: nil)).to be(false)
    expect(store.read("keep")).to eq("a" * 50)
    expect(store.read("big")).to be_nil
    expect(store.count).to eq(1)
  end

  it "keeps a newly written entry whose cost is between 75% and 100% of size" do
    store = described_class.new(size: 500)
    store.write("old", "a" * 100, expires_at: nil)

    # Cost = 3 + 300 + 120 = 423 (> 375 = 75% of 500, <= 500)
    expect(store.write("new", "b" * 300, expires_at: nil)).to be(true)
    expect(store.read("old")).to be_nil
    expect(store.read("new")).to eq("b" * 300)
    expect(store.count).to eq(1)
  end
end
