# frozen_string_literal: true

require "bigdecimal"
require "date"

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

    it "rejects non-Integer amounts on increment and decrement" do
      [1.5, "1", nil, true, Complex(1, 0), Rational(1, 2)].each do |bad|
        expect { cache.increment("n", bad) }.to raise_error(ArgumentError, /amount/)
        expect { cache.decrement("n", bad) }.to raise_error(ArgumentError, /amount/)
      end
      expect(cache.read("n")).to be_nil
    end

    it "raises InvalidValueError for non-Integer cached values including octal strings, false, and nil" do
      ["010", "42", false, nil, 1.5, {"count" => 1}].each_with_index do |stored, idx|
        key = "bad:#{idx}"
        cache.write(key, stored)

        expect { cache.increment(key) }.to raise_error(Mankai::Cache::InvalidValueError)
        expect { cache.decrement(key) }.to raise_error(Mankai::Cache::InvalidValueError)
        expect(cache.read(key)).to eq(stored)
      end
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
      target = described_class.new(store: store, clock: clock)
      target.write_multi({"a" => 1, "b" => 2})
      calls = 0
      allow(target).to receive(:key_for).and_wrap_original do |original, key|
        calls += 1
        original.call(key)
      end

      expect(target.read_multi("a", "b")).to eq("a" => 1, "b" => 2)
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

  describe "expiry and version edge cases" do
    let(:invalid_durations) do
      [
        Float::NAN,
        Float::INFINITY,
        -Float::INFINITY,
        BigDecimal("NaN"),
        BigDecimal("Infinity"),
        Complex(1, 0),
        Complex(0, 1),
        10**400,
        false,
        true,
        "10"
      ]
    end

    it "expires entries written with expires_at: Time.at(0) and Time.at(-100)" do
      cache.write("epoch", 1, expires_at: Time.at(0))
      cache.write("pre_epoch", 2, expires_at: Time.at(-100))
      expect(cache.read("epoch")).to be_nil
      expect(cache.exist?("epoch")).to be(false)
      expect(cache.read("pre_epoch")).to be_nil
      expect(cache.exist?("pre_epoch")).to be(false)

      cache.write_multi({"m_epoch" => 1, "m_past" => 2}, expires_at: Time.at(0))
      expect(cache.read_multi("m_epoch", "m_past")).to eq({})
    end

    it "transitions epoch 0 and pre-1970 entries from live to expired across FakeClock" do
      pre_epoch_clock = FakeClock.new(Time.at(-200))
      pre_epoch_cache = described_class.new(store: store, clock: pre_epoch_clock)

      pre_epoch_cache.write("pre", 1, expires_at: Time.at(-100))
      pre_epoch_cache.write("epoch", 2, expires_at: Time.at(0))
      expect(pre_epoch_cache.read("pre")).to eq(1)
      expect(pre_epoch_cache.read("epoch")).to eq(2)

      pre_epoch_clock.advance(100)
      expect(pre_epoch_cache.read("pre")).to be_nil
      expect(pre_epoch_cache.read("epoch")).to eq(2)
      expect(pre_epoch_cache.exist?("epoch")).to be(true)

      pre_epoch_clock.advance(100)
      expect(pre_epoch_cache.read("epoch")).to be_nil
      expect(pre_epoch_cache.exist?("epoch")).to be(false)
    end

    it "honors explicit nil expiry and expires_at: Time.at(0) overriding default expires_in" do
      cache.write("plain", 1, expires_in: nil, expires_at: nil)
      clock.advance(10**9)
      expect(cache.read("plain")).to eq(1)
      expect(cache.coder.load(store.read("plain")).expires_at).to be_nil

      default_cache = described_class.new(store: store, clock: clock, expires_in: 60)
      default_cache.write("forever", 1, expires_in: nil)
      default_cache.write("epoch", 2, expires_at: Time.at(0))
      expect(default_cache.read("epoch")).to be_nil

      clock.advance(120)
      expect(default_cache.read("forever")).to eq(1)
    end

    it "accepts finite numeric durations and epoch timestamps" do
      [0, -1, 1.5, Rational(1, 2), BigDecimal("1.5")].each_with_index do |duration, index|
        expect(cache.write("dur_#{index}", index, expires_in: duration)).to be(true)
      end

      expect(cache.read("dur_0")).to be_nil
      expect(cache.read("dur_1")).to be_nil
      expect(cache.read("dur_2")).to eq(2)
      expect(cache.read("dur_3")).to eq(3)
      expect(cache.read("dur_4")).to eq(4)

      expect(cache.write("at_num", 1, expires_at: clock.now.to_f + 5)).to be(true)
      expect(cache.read("at_num")).to eq(1)
    end

    it "rejects invalid expires_in across write, write_multi, fetch, fetch_multi, increment, and decrement" do
      cache.write("existing", 1)
      cache.write("counter", 5)

      invalid_durations.each do |bad|
        expect { cache.write("k", 1, expires_in: bad) }.to raise_error(ArgumentError, /expires_in/)
        expect(cache.exist?("k")).to be(false)
        expect { cache.write("k", 1, expires_in: bad, expires_at: clock.now + 10) }
          .to raise_error(ArgumentError, /expires_in/)
        expect { cache.write_multi({"k" => 1}, expires_in: bad) }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.fetch("k", expires_in: bad) { 1 } }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.fetch("existing", expires_in: bad) { 2 } }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.fetch_multi("k", expires_in: bad) { 1 } }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.fetch_multi("existing", expires_in: bad) { 2 } }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.increment("n", expires_in: bad) }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.increment("counter", expires_in: bad) }.to raise_error(ArgumentError, /expires_in/)
        expect { cache.decrement("n", expires_in: bad) }.to raise_error(ArgumentError, /expires_in/)
      end
    end

    it "rejects invalid expires_at across write, write_multi, fetch, and fetch_multi" do
      cache.write("existing", 1)
      invalid_times = invalid_durations + [Time.at(10**400), Date.today]

      invalid_times.each do |bad|
        expect { cache.write("k", 1, expires_at: bad) }.to raise_error(ArgumentError, /expires_at/)
        expect(cache.exist?("k")).to be(false)
        expect { cache.write_multi({"k" => 1}, expires_at: bad) }.to raise_error(ArgumentError, /expires_at/)
        expect { cache.fetch("k", expires_at: bad) { 1 } }.to raise_error(ArgumentError, /expires_at/)
        expect { cache.fetch("existing", expires_at: bad) { 2 } }.to raise_error(ArgumentError, /expires_at/)
        expect { cache.fetch_multi("k", expires_at: bad) { 1 } }.to raise_error(ArgumentError, /expires_at/)
        expect { cache.fetch_multi("existing", expires_at: bad) { 2 } }.to raise_error(ArgumentError, /expires_at/)
      end
    end

    it "rejects Float::MAX overflow when added to a huge clock timestamp" do
      huge_clock = -> { 1e308 }
      huge_cache = described_class.new(store: store, clock: huge_clock)

      expect { huge_cache.write("a", 1, expires_in: Float::MAX) }
        .to raise_error(ArgumentError, /non-finite expiry/)

      huge_cache.write("stale", "old", expires_at: 1e307)
      expect { huge_cache.fetch("stale", race_condition_ttl: Float::MAX) { "new" } }
        .to raise_error(ArgumentError, /non-finite expiry/)
    end

    it "rejects invalid race_condition_ttl on hits, misses, and expired entries without resurrecting stale entries" do
      cache.write("live", "fresh", expires_in: 60)
      cache.write("stale", "old", expires_in: 10)
      clock.advance(11)

      [Float::NAN, Float::INFINITY, -Float::INFINITY, Complex(1, 0), 1i, false, "5"].each do |bad|
        expect { cache.fetch("live", race_condition_ttl: bad) { "new" } }
          .to raise_error(ArgumentError, /race_condition_ttl/)
        expect { cache.fetch("missing", race_condition_ttl: bad) { "new" } }
          .to raise_error(ArgumentError, /race_condition_ttl/)
        expect { cache.fetch("stale", race_condition_ttl: bad) { "new" } }
          .to raise_error(ArgumentError, /race_condition_ttl/)
        expect(cache.read("stale")).to be_nil
      end
    end

    it "raises ConfigurationError when initialized with an invalid default expires_in" do
      invalid_durations.each do |bad|
        expect { described_class.new(store: store, expires_in: bad) }
          .to raise_error(Mankai::Cache::ConfigurationError, /expires_in/)
      end
    end

    it "raises SerializationError for oversized explicit version and cache_version" do
      expect { cache.write("a", 1, version: "v" * 65_536) }
        .to raise_error(Mankai::Cache::SerializationError, /65535/)

      oversized = Struct.new(:cache_key, :cache_version).new("books/1", "é" * 32_768)
      expect { cache.write(oversized, "card") }
        .to raise_error(Mankai::Cache::SerializationError, /65535/)
    end
  end

  describe "fetch, read_multi, and fetch_multi edge cases" do
    it "does not resurrect an expired stale entry when race_condition_ttl and skip_nil: true receive nil" do
      cache.write("item", "stale", expires_in: 10)
      clock.advance(11)

      result = cache.fetch("item", race_condition_ttl: 30, skip_nil: true) { |_key| nil }
      expect(result).to be_nil
      expect(cache.read("item")).to be_nil
      expect(cache.exist?("item")).to be(false)
    end

    it "rejects unknown keyword options on fetch and fetch_multi on both hits and misses before running blocks" do
      cache.write("hit", "cached")
      ran = false

      expect { cache.fetch("hit", expire_in: 60) { ran = true } }.to raise_error(ArgumentError, /expire_in/)
      expect { cache.fetch("miss", expire_in: 60) { ran = true } }.to raise_error(ArgumentError, /expire_in/)
      expect { cache.fetch_multi("hit", expire_in: 60) { ran = true } }.to raise_error(ArgumentError, /expire_in/)
      expect { cache.fetch_multi("miss", expire_in: 60) { ran = true } }.to raise_error(ArgumentError, /expire_in/)
      expect(ran).to be(false)
    end

    it "preserves colliding keys and checks each key's version independently in read_multi and fetch_multi" do
      cache.write("a", "val")
      expect(cache.read_multi("a", :a)).to eq("a" => "val", :a => "val")

      calls = []
      fetched = cache.fetch_multi("a", :a) do |key|
        calls << key
        "computed"
      end
      expect(fetched).to eq("a" => "val", :a => "val")
      expect(calls).to be_empty
      expect(cache.read("a")).to eq("val")

      v1 = Struct.new(:cache_key, :cache_version).new("book/1", "1")
      v2 = Struct.new(:cache_key, :cache_version).new("book/1", "2")
      cache.write(v2, "second")
      expect(cache.read_multi(v1, v2)).to eq(v2 => "second")
    end

    it "invokes the fetch_multi block only once for duplicate missing keys" do
      calls = []
      result = cache.fetch_multi("miss", "miss", "other") do |key|
        calls << key
        "val:#{key}"
      end

      expect(calls).to eq(["miss", "other"])
      expect(result).to eq("miss" => "val:miss", "other" => "val:other")
    end
  end
end
