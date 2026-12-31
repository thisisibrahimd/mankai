# frozen_string_literal: true

RSpec.describe Mankai::Cache do
  subject(:cache) { described_class.new(store: store, clock: clock) }

  let(:store) { Mankai::Cache::Stores::Memory.new }
  let(:clock) { FakeClock.new }

  describe "#read and #write" do
    it "round-trips JSON data by default" do
      value = {"title" => "Dune", "tags" => ["sf"], "year" => 1965}
      cache.write("book", value)
      expect(cache.read("book")).to eq(value)
    end

    it "round-trips Ruby objects with explicit :marshal serializer" do
      marshal_cache = described_class.new(store: store, clock: clock, coder: Mankai::Cache::Coder.new(serializer: :marshal))
      value = {title: "Dune", tags: [:sf], at: Time.utc(2026)}
      marshal_cache.write("book", value)
      expect(marshal_cache.read("book")).to eq(value)
    end

    it "misses for unknown keys" do
      expect(cache.read("nothing")).to be_nil
      expect(cache.exist?("nothing")).to be(false)
    end

    it "expires entries" do
      cache.write("a", 1, expires_in: 60)
      clock.advance(59)
      expect(cache.read("a")).to eq(1)
      clock.advance(1)
      expect(cache.read("a")).to be_nil
      expect(cache.exist?("a")).to be(false)
    end

    it "takes an expiry time" do
      cache.write("a", 1, expires_at: clock.now + 10)
      clock.advance(11)
      expect(cache.read("a")).to be_nil
    end

    it "uses the default expires_in" do
      cache = described_class.new(store: store, clock: clock, expires_in: 5)
      cache.write("a", 1)
      clock.advance(5)
      expect(cache.read("a")).to be_nil
    end

    it "misses when the version differs" do
      cache.write("a", 1, version: "1")
      expect(cache.read("a", version: "1")).to eq(1)
      expect(cache.read("a", version: "2")).to be_nil
      expect(cache.read("a")).to be_nil
    end

    it "compares versions as strings, so non-String versions match" do
      cache.write("a", 1, version: 3)
      expect(cache.read("a", version: 3)).to eq(1)
      expect(cache.read("a", version: "3")).to eq(1)
      expect(cache.exist?("a", version: 3)).to be(true)
      expect(cache.read_multi("a", version: 3)).to eq("a" => 1)
      expect(cache.fetch("a", version: 3) { |_key| 2 }).to eq(1)
      expect(cache.fetch_multi("a", version: 3) { |_key| 2 }).to eq("a" => 1)
      expect(cache.read("a", version: 4)).to be_nil
    end

    it "treats an empty version as none" do
      cache.write("a", 1, version: "")
      expect(cache.read("a")).to eq(1)
      expect(cache.read("a", version: "")).to eq(1)
    end

    it "raises SerializationError for values the serializer cannot dump" do
      value = Class.new.new
      expect { cache.write("a", value) }
        .to raise_error(Mankai::Cache::SerializationError, /cannot cache .*to_h/)
      expect { cache.fetch("b") { |_key| -> {} } }
        .to raise_error(Mankai::Cache::SerializationError, /cannot cache Proc/)
    end

    it "takes the key and version from objects that have them" do
      book = CacheSpecHelpers::Book.new(1, Time.utc(2026, 1, 1))
      cache.write(book, "card")
      expect(cache.read(book)).to eq("card")

      book.updated_at = Time.utc(2026, 1, 2)
      expect(cache.read(book)).to be_nil
      expect(cache.read(["books/1"])).to be_nil
    end

    it "caches nil and false" do
      cache.write("nil", nil)
      cache.write("false", false)
      expect(cache.exist?("nil")).to be(true)
      expect(cache.read("false")).to be(false)
    end
  end

  describe "#fetch" do
    it "runs the block on a miss only" do
      calls = 0
      2.times { expect(cache.fetch(["book", 1]) { calls += 1 }).to eq(1) }
      expect(calls).to eq(1)
    end

    it "yields the key" do
      yielded = nil
      expect(cache.fetch(:a) { |key|
        yielded = key
        key.to_s
      }).to eq("a")
      expect(yielded).to eq(:a)
    end

    it "runs the block again when forced" do
      cache.write("a", 1)
      expect(cache.fetch("a", force: true) { 2 }).to eq(2)
      expect(cache.read("a")).to eq(2)
    end

    it "does not store nil with skip_nil" do
      cache.fetch("a", skip_nil: true) { nil }
      expect(cache.exist?("a")).to be(false)
    end

    it "passes write options on" do
      cache.fetch("a", expires_in: 10, version: "v1") { 1 }
      expect(cache.read("a", version: "v1")).to eq(1)
      clock.advance(10)
      expect(cache.read("a", version: "v1")).to be_nil
    end

    it "needs a block" do
      expect { cache.fetch("a") }.to raise_error(ArgumentError)
    end

    it "serves the stale value to others while one caller recomputes, with race_condition_ttl" do
      cache.write("a", "old", expires_in: 10)
      clock.advance(11)

      seen_by_others = nil
      value = cache.fetch("a", race_condition_ttl: 5, expires_in: 10) do
        seen_by_others = cache.fetch("a", race_condition_ttl: 5) { "computed twice" }
        "new"
      end

      expect(seen_by_others).to eq("old")
      expect(value).to eq("new")
      expect(cache.read("a")).to eq("new")
    end
  end

  describe "#read_multi, #write_multi and #fetch_multi" do
    it "reads several keys, leaving out misses" do
      cache.write_multi({"a" => 1, ["b", 2] => 2})
      expect(cache.read_multi("a", ["b", 2], "c")).to eq("a" => 1, ["b", 2] => 2)
    end

    it "computes only the missing values, in the order given" do
      cache.write("b", "cached")
      computed = []
      values = cache.fetch_multi("a", "b", "c") do |key|
        computed << key
        key.upcase
      end
      expect(values).to eq("a" => "A", "b" => "cached", "c" => "C")
      expect(computed).to eq(%w[a c])
      expect(cache.read("c")).to eq("C")
    end

    it "returns but does not store nil with skip_nil" do
      expect(cache.fetch_multi("a", skip_nil: true) { nil }).to eq("a" => nil)
      expect(cache.exist?("a")).to be(false)
    end

    it "skips expired entries" do
      cache.write_multi({"a" => 1}, expires_in: 1)
      clock.advance(1)
      expect(cache.read_multi("a")).to eq({})
    end
  end

  describe "#delete" do
    it "deletes one or several entries" do
      cache.write_multi({"a" => 1, "b" => 2, "c" => 3})
      expect(cache.delete("a")).to be(true)
      expect(cache.delete_multi(%w[b c d])).to eq(2)
      expect(cache.read_multi("a", "b", "c")).to eq({})
    end
  end

  describe "#increment and #decrement" do
    it "counts from zero" do
      expect(cache.increment("n")).to eq(1)
      expect(cache.increment("n", 5)).to eq(6)
      expect(cache.decrement("n", 2)).to eq(4)
      expect(cache.read("n")).to eq(4)
    end

    it "keeps the first expiry" do
      cache.increment("n", expires_in: 10)
      clock.advance(5)
      cache.increment("n", expires_in: 10)
      clock.advance(5)
      expect(cache.read("n")).to be_nil
      expect(cache.increment("n")).to eq(1)
    end

    it "uses the key's version, so read finds the count" do
      post = Struct.new(:cache_key, :cache_version).new("posts/1", 3)
      expect(cache.increment(["views", post])).to eq(1)
      expect(cache.increment(["views", post])).to eq(2)
      expect(cache.read(["views", post])).to eq(2)

      post.cache_version = 4
      expect(cache.read(["views", post])).to be_nil
      expect(cache.increment(["views", post])).to eq(1)
    end

    it "keeps counting an entry written with the same version" do
      cache.write("n", 5, version: "v1")
      expect(cache.increment("n", version: "v1")).to eq(6)
      expect(cache.read("n", version: "v1")).to eq(6)
      expect(cache.increment("n")).to eq(1)
    end
  end

  describe "#clear and #cleanup" do
    it "clears the store" do
      cache.write("a", 1)
      cache.clear
      expect(cache.read("a")).to be_nil
    end

    it "deletes expired entries from the store" do
      cache.write("a", 1, expires_in: 1)
      cache.write("b", 1)
      clock.advance(2)
      cache.cleanup
      expect(store.count).to eq(1)
    end
  end

  describe "#key_for" do
    it "rejects a max_key_size too small for the digest suffix" do
      expect { described_class.new(max_key_size: 71) }.to raise_error(Mankai::Cache::ConfigurationError)
      cache = described_class.new(max_key_size: 72)
      expect(cache.key_for("x" * 100).bytesize).to eq(72)
    end

    it "prefixes the namespace" do
      expect(described_class.new(namespace: "app").key_for(["a", 1])).to eq("app:a/1")
    end

    it "shortens long keys with a digest, keeping them unique" do
      long = "x" * 300
      key = cache.key_for(long)
      expect(key.bytesize).to be <= 250
      expect(key).to end_with(Digest::SHA256.hexdigest(long))
      expect(cache.key_for("#{long}y")).not_to eq(key)

      cache.write(long, 1)
      expect(cache.read(long)).to eq(1)
    end
  end

  describe "events" do
    it "publishes hits and misses on the notifications bus" do
      require "dry/monitor"
      notifications = Dry::Monitor::Notifications.new(:test)
      events = []
      cache = described_class.new(instrumenter: Mankai::Cache::Instrumenter.new(notifications))
      %w[read exist fetch write].each do |name|
        notifications.subscribe(:"mankai.cache.#{name}") { |event| events << [event.id, event.payload] }
      end

      cache.read("a")
      cache.exist?("a")
      cache.fetch("a") { |_key| 1 }
      cache.exist?("a")
      cache.fetch("a") { |_key| 1 }

      expect(events.map { |id, payload| [id, payload[:key], payload[:hit]] }).to eq([
        [:"mankai.cache.read", "a", false],
        [:"mankai.cache.exist", "a", false],
        [:"mankai.cache.write", "a", nil],
        [:"mankai.cache.fetch", "a", false],
        [:"mankai.cache.exist", "a", true],
        [:"mankai.cache.fetch", "a", true]
      ])
    end

    it "does not recompute key_for for hits in read_multi" do
      cache.write_multi({"a" => 1, "b" => 2})
      calls = 0
      allow(cache).to receive(:key_for).and_wrap_original do |original, key|
        calls += 1
        original.call(key)
      end

      expect(cache.read_multi("a", "b")).to eq("a" => 1, "b" => 2)
      expect(calls).to eq(2)
    end

    it "publishes failed operations with the exception and the time taken" do
      require "dry/monitor"
      notifications = Dry::Monitor::Notifications.new(:test)
      events = []
      cache = described_class.new(instrumenter: Mankai::Cache::Instrumenter.new(notifications))
      notifications.subscribe(:"mankai.cache.fetch") { |event| events << event }

      expect { cache.fetch("a") { |_key| raise "boom" } }.to raise_error(RuntimeError, "boom")
      expect(events.size).to eq(1)
      expect(events.first[:exception]).to be_a(RuntimeError)
      expect(events.first[:time]).to be_a(Integer)
      expect(events.first[:hit]).to be(false)
    end
  end
end
