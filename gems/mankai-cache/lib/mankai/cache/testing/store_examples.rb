# frozen_string_literal: true

# Shared examples for the Store contract, for store specs:
#
#   require "mankai/cache/testing/store_examples"
#
#   RSpec.describe MyStore do
#     subject(:store) { MyStore.new }
#
#     it_behaves_like "a mankai-cache store"
#   end
#
# Pass `cleanup: false` for stores whose cleanup does not delete entries by their expiry time.
#
# @api public
# @since 0.1.0
RSpec.shared_examples "a mankai-cache store" do |cleanup: true|
  it "writes, reads and deletes entries" do
    expect(store.read("a")).to be_nil
    expect(store.write("a", "one".b, expires_at: nil)).to be(true)
    expect(store.read("a")).to eq("one".b)

    store.write("a", "two".b, expires_at: nil)
    expect(store.read("a")).to eq("two".b)

    expect(store.delete("a")).to be(true)
    expect(store.delete("a")).to be(false)
    expect(store.read("a")).to be_nil
  end

  it "keeps binary data intact" do
    data = (0..255).map(&:chr).join.b
    store.write("bin", data, expires_at: nil)
    expect(store.read("bin")).to eq(data)
  end

  it "reads, writes and deletes several entries" do
    store.write_multi({"a" => "1", "b" => "2"}, expires_at: nil)
    expect(store.read_multi(%w[a b c])).to eq("a" => "1", "b" => "2")
    expect(store.delete_multi(%w[a c])).to eq(1)
    expect(store.read_multi(%w[a b])).to eq("b" => "2")
  end

  it "updates an entry with the block's result" do
    store.update("counter") do |data|
      expect(data).to be_nil
      ["1", nil]
    end
    store.update("counter") { |data| [(Integer(data) + 1).to_s, nil] }
    expect(store.read("counter")).to eq("2")
  end

  it "clears every entry" do
    store.write("a", "1", expires_at: nil)
    store.clear
    expect(store.read("a")).to be_nil
  end

  it "deletes expired entries on cleanup", if: cleanup do
    now = Time.now.to_f
    store.write("old", "1", expires_at: now - 1)
    store.write("new", "2", expires_at: now + 60)
    store.write("forever", "3", expires_at: nil)
    store.write("epoch", "4", expires_at: 0.0)
    store.write("pre_epoch", "5", expires_at: -100.0)
    store.cleanup(now)
    expect(store.read("old")).to be_nil
    expect(store.read("epoch")).to be_nil
    expect(store.read("pre_epoch")).to be_nil
    expect(store.read("new")).to eq("2")
    expect(store.read("forever")).to eq("3")
  end
end
