# frozen_string_literal: true

RSpec.describe Mankai::Cache::Stores::Null do
  subject(:store) { described_class.new }

  it "keeps nothing" do
    store.write("a", "1", expires_at: nil)
    expect(store.read("a")).to be_nil
    expect(store.read_multi(["a"])).to eq({})
    expect(store.delete("a")).to be(false)
  end

  it "makes fetch always run its block" do
    cache = Mankai::Cache.new(store: store)
    calls = 0
    2.times { cache.fetch("a") { calls += 1 } }
    expect(calls).to eq(2)
  end
end
