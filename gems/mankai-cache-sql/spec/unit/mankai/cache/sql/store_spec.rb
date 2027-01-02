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
    expect(store.delete("a")).to be(false)
    expect(store.delete_multi(["a"])).to eq(0)
    expect(entries.count).to eq(1)
  end

  it "increments safely from many threads" do
    stores = Array.new(4) { described_class.new(db: DB, expiry: :inline) }
    threads = stores.map do |each_store|
      Thread.new { 25.times { each_store.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] } } }
    end
    threads.each(&:join)
    expect(store.read("n")).to eq("100")
  end

  it "increments new keys safely when the first increments race" do
    stores = Array.new(4) { described_class.new(db: DB, expiry: :inline) }
    20.times do |i|
      gate = Queue.new
      threads = stores.map do |each_store|
        Thread.new do
          gate.pop
          each_store.update("race#{i}") { |data| [(Integer(data || "0") + 1).to_s, nil] }
        end
      end
      stores.size.times { gate << true }
      threads.each(&:join)
    end
    expect(Array.new(20) { |i| store.read("race#{i}") }).to all(eq("4"))
  end

  it "retries an update that the database aborted as a deadlock" do
    fault_store = described_class.new(db: DB, expiry: :inline, clock: clock)
    calls = 0
    allow(fault_store).to receive(:update_once).and_wrap_original do |original, *args, &block|
      calls += 1
      raise Sequel::SerializationFailure, "Deadlock found" if calls == 1

      original.call(*args, &block)
    end
    fault_store.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] }
    expect(fault_store.read("n")).to eq("1")
    expect(calls).to eq(2)
  end

  it "raises a deadlock inside the caller's transaction instead of retrying" do
    fault_store = described_class.new(db: DB, expiry: :inline, clock: clock)
    allow(fault_store).to receive(:update_once).and_raise(Sequel::SerializationFailure, "Deadlock found")
    expect do
      DB.transaction { fault_store.update("n") { |data| [data, nil] } }
    end.to raise_error(Sequel::SerializationFailure)
    expect(fault_store).to have_received(:update_once).once
  end

  it "bounds retries and raises SerializationFailure when update_once keeps hitting insert conflicts" do
    fault_store = described_class.new(db: DB, expiry: :inline, clock: clock)
    allow(fault_store).to receive(:update_once).and_return(false)
    expect do
      DB.transaction { fault_store.update("stuck") { |data| [data || "1", nil] } }
    end.to raise_error(Sequel::SerializationFailure, /after #{described_class::UPDATE_ATTEMPTS} attempts/o)
    expect(fault_store).to have_received(:update_once).exactly(described_class::UPDATE_ATTEMPTS).times
  end

  it "deduplicates identical key_hash entries in write_multi keeping the last value" do
    utf8_key = "café"
    binary_key = utf8_key.b
    expect(utf8_key.eql?(binary_key)).to be(false)

    store.write_multi({utf8_key => "first", binary_key => "second", "other" => "ok"}, expires_at: nil)

    expect(entries.count).to eq(2)
    expect(store.read(utf8_key)).to eq("second")
    expect(store.read("other")).to eq("ok")
  end

  it "works behind a cache" do
    cache = Mankai::Cache.new(store: store, clock: clock)
    expect(cache.fetch(["book", 1], expires_in: 60) { |_key| {"title" => "Dune"} }).to eq("title" => "Dune")
    expect(cache.read(["book", 1])).to eq("title" => "Dune")
    expect(cache.increment("views", 3)).to eq(3)
    clock.advance(61)
    expect(cache.read(["book", 1])).to be_nil
  end

  it "rejects unknown expiry modes" do
    expect { described_class.new(db: DB, expiry: :cron) }.to raise_error(Mankai::Cache::ConfigurationError)
  end

  it "rejects unsafe table names" do
    expect { described_class.new(db: DB, table: :"cache_entries; DROP TABLE users") }
      .to raise_error(Mankai::Cache::ConfigurationError, /invalid table/)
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

    it "reaches old entries behind hot keys that keep the oldest ids" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_age: 60, expiry_batch_size: 4)
      fill(store, 4) # hot keys: the oldest ids
      4.times { |i| store.write("cold#{i}", "x", expires_at: nil) }
      clock.advance(40)
      fill(store, 4) # rewritten while young, so they keep the oldest ids
      clock.advance(30) # the cold keys are now past max_age; the hot keys aren't

      3.times { store.cleanup }
      expect(entries.select_map(:key)).to match_array(%w[key0 key1 key2 key3])
    end

    it "counts entries by the ids in use, when upserts and deletes leave ids unused" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_age: nil, max_entries: 50,
        expiry_batch_size: 1000)
      5.times { fill(store, 20) }
      store.delete("key0")
      store.write("new", "x", expires_at: nil)
      expect(store.expiry.estimated_entries).to eq(20)
      expect(store.expiry).not_to be_over_limits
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

    it "honors an explicit Time or Numeric timestamp in #cleanup and rejects invalid timestamps" do
      store = described_class.new(db: DB, expiry: :inline, clock: clock, max_age: 60, expiry_batch_size: 10)
      fill(store, 2)

      expect(store.cleanup(clock.now + 30)).to eq(0)
      expect(store.cleanup((clock.now + 61).to_f)).to eq(2)
      expect(entries.count).to eq(0)
      expect { store.cleanup("later") }.to raise_error(ArgumentError, /now/)
      expect { store.cleanup(Float::NAN) }.to raise_error(ArgumentError, /now/)
    end

    it "refuses to spawn background expiry threads after #close and waits for in-flight passes across concurrent callers" do
      entered = Queue.new
      release = Queue.new
      expiry_runs = 0
      store = described_class.new(db: DB, clock: clock, max_age: 60, expiry_batch_size: 2)
      allow(store.expiry).to receive(:call) do |_now|
        expiry_runs += 1
        entered << true
        release.pop
        0
      end

      store.write("first", "v", expires_at: nil)
      entered.pop

      closer1 = Thread.new { store.close }
      closer2 = Thread.new { store.close }
      Thread.pass until closer1.status == "sleep" && closer2.status == "sleep"

      expect(closer1.alive?).to be(true)
      expect(closer2.alive?).to be(true)

      release << true
      closer1.join(5)
      closer2.join(5)
      expect(closer1.alive?).to be(false)
      expect(closer2.alive?).to be(false)
      scheduler = store.instance_variable_get(:@scheduler)
      expect(scheduler.instance_variable_get(:@state)[:expiring]).to be_nil

      # Racing writes after close must not spawn any new background expiry threads.
      3.times { |i| store.write("after#{i}", "v", expires_at: nil) }
      expect(scheduler.instance_variable_get(:@state)[:expiring]).to be_nil
      expect(expiry_runs).to eq(1)
    end

    it "resets inherited expiry thread, write counter, and closed state after a fork" do
      skip "fork unavailable" unless Process.respond_to?(:fork)

      store = described_class.new(db: DB, clock: clock, max_age: 60, expiry_batch_size: 4)
      store.write("old", "v", expires_at: nil)
      # Simulate an inherited parent expiry thread handle and non-zero counter before fork.
      parent_thread = Thread.new { nil }.join
      scheduler_state = store.instance_variable_get(:@scheduler).instance_variable_get(:@state)
      scheduler_state[:expiring] = parent_thread
      scheduler_state[:writes] = 1
      DB.disconnect

      reader, writer = IO.pipe
      pid = fork do
        reader.close
        clock.advance(120)
        # Child must reset parent writes/expiring without joining parent_thread, and run its own expiry.
        store.write("child1", "v", expires_at: nil)
        after_first_write_pid = scheduler_state[:pid]
        after_first_write_count = scheduler_state[:writes]
        store.write("child2", "v", expires_at: nil)
        store.close
        remaining = DB[:cache_entries].select_map(:key).sort
        writer.write("#{after_first_write_pid == Process.pid}|#{after_first_write_count}|#{remaining.join(",")}")
        writer.close
        exit!(0)
      end
      writer.close
      output = reader.read
      reader.close
      _, status = Process.wait2(pid)

      expect(status).to be_success
      expect(output).to eq("true|1|child1,child2")
    end

    it "validates store options and table encoding with ConfigurationError" do
      bad_utf8 = "\xFF".dup.force_encoding("UTF-8")
      utf16 = "cache_entries".encode("UTF-16BE")

      expect { described_class.new(db: DB, expiry_batch_size: "100") }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, expiry_batch_size: 0) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, max_age: -1) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, max_age: Float::INFINITY) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, max_entries: 0) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, max_size: -5) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, clock: :not_callable) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, on_error: :not_callable) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, table: bad_utf8) }.to raise_error(Mankai::Cache::ConfigurationError)
      expect { described_class.new(db: DB, table: utf16) }.to raise_error(Mankai::Cache::ConfigurationError)
    end

    it "warns about missing SQLite busy_handler_timeout on direct Store.new",
      if: DATABASE_URL.start_with?("sqlite") do
      plain = Sequel.connect(DATABASE_URL)
      expect { described_class.new(db: plain, expiry: :inline) }.to output(/busy_handler_timeout/).to_stderr
    ensure
      plain&.disconnect
    end

    it "normalizes created_at and cleanup cutoffs to UTC across non-UTC timezones" do
      old_tz = ENV.fetch("TZ", nil)
      old_db_tz = Sequel.database_timezone
      old_app_tz = Sequel.application_timezone
      ENV["TZ"] = "America/New_York"
      Sequel.database_timezone = nil
      Sequel.application_timezone = nil

      created = Time.utc(2027, 6, 15, 12, 0, 0)
      store = described_class.new(db: DB, max_age: 60, expiry: :inline, clock: -> { created })
      store.write("tz_key", "payload".b, expires_at: nil)

      expect(store.cleanup((created + 30).to_f)).to eq(0)
      expect(store.cleanup((created + 30).getlocal)).to eq(0)
      expect(store.cleanup((created + 120).to_f)).to eq(1)

      store.write("tz_local_key", "payload".b, expires_at: nil)
      expect(store.cleanup((created + 120).getlocal)).to eq(1)
    ensure
      old_tz.nil? ? ENV.delete("TZ") : ENV["TZ"] = old_tz
      Sequel.database_timezone = old_db_tz
      Sequel.application_timezone = old_app_tz
    end
  end
end
