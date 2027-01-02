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

      it "bounds each index scan query with LIMIT and drains within the late-commit window" do
        [1, 2, 3, 4, 5, 6].each { |id| row(id) }
        queries = []
        logger = Object.new
        logger.define_singleton_method(:info) { |msg| queries << msg }
        DB.loggers << logger
        begin
          tick
          tick(0)
          tick(0)
        ensure
          DB.loggers.delete(logger)
        end

        scan_queries = queries.select { |sql| sql.include?("stream_hash") }
        expect(scan_queries).not_to be_empty
        expect(scan_queries).to all(match(/\bLIMIT\s+#{batch_size + 1}\b/i))
        expect(received.map(&:id)).to eq([1, 2, 3, 4, 5, 6])
      end
    end

    it "advances the watermark and read floor on quiet workers with non-empty watched streams" do
      unwatched_hash = Mankai::Sockets::SQL::Backend.stream_hash("other:1")
      [1, 2, 3, 4, 5].each do |id|
        DB[table].insert(
          id: id, stream_hash: unwatched_hash, stream: "other:1", payload: "{}", created_at: Time.now.utc
        )
      end

      tick
      tick(6)

      expect(late.instance_variable_get(:@last_id)).to eq(5)
      expect(late.send(:read_floor)).to eq(5)
    end

    it "keeps mark and read floor monotonic when the table is emptied by trimming" do
      [1, 2, 3].each { |id| row(id) }
      tick
      tick(6)
      expect(late.send(:read_floor)).to eq(3)

      DB[table].delete
      tick(6)

      expect(late.instance_variable_get(:@mark)).to eq(3)
      expect(late.send(:read_floor)).to eq(3)
    end

    it "isolates poison-pill delivery errors without replaying preceding rows" do
      errors = []
      poison_listener = described_class.new(
        db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
        on_message: lambda { |broadcast|
          raise "poison row" if broadcast.id == 2

          received << broadcast
        },
        polling_interval: 0.01, batch_size: 10, silence_polling: true,
        instrumenter: Object.new.tap { |obj| obj.define_singleton_method(:instrument) { |*args| errors << args } },
        late_commit_window: 5, monotonic: -> { clock[0] }
      )
      poison_listener.send(:reset, 0)

      [1, 2, 3].each { |id| row(id) }
      poison_listener.send(:tick)
      clock[0] += 1
      poison_listener.send(:tick)

      expect(received.map(&:id)).to eq([1, 3])
      expect(errors.size).to eq(1)
      expect(errors.first[0]).to eq(:error)
      expect(poison_listener.instance_variable_get(:@last_id)).to eq(3)
    end
  end

  it "wakes immediately on stop during a long polling interval" do
    slow_ticks = Queue.new
    slow = described_class.new(
      db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
      on_message: ->(_broadcast) {}, polling_interval: 10.0, batch_size: 10,
      silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL
    )
    allow(slow).to receive(:tick).and_wrap_original do |original, *args|
      original.call(*args)
    ensure
      slow_ticks << true
    end

    slow.start
    expect(slow_ticks.pop(timeout: 2)).to be(true)

    started_stop = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    slow.stop
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_stop
    expect(elapsed).to be < 1.0
  ensure
    slow&.stop
  end

  it "coordinates concurrent start while stop is joining an active tick without deadlocking" do
    in_tick = Queue.new
    release_tick = Queue.new
    first = true
    restarting = described_class.new(
      db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
      on_message: ->(broadcast) { received << broadcast }, polling_interval: 0.01, batch_size: 10,
      silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL
    )
    allow(restarting).to receive(:tick).and_wrap_original do |original, *args|
      if first
        first = false
        in_tick << true
        release_tick.pop
      end
      original.call(*args)
    end

    restarting.start
    expect(in_tick.pop(timeout: 2)).to be(true)

    stopper = Thread.new { restarting.stop }
    Thread.pass until restarting.send(:stopping?)
    starter = Thread.new { restarting.start }

    release_tick << true
    expect(stopper.join(2)).to eq(stopper)
    expect(starter.join(2)).to eq(starter)
    expect(restarting.instance_variable_get(:@thread)).to be_alive
  ensure
    restarting&.stop
  end

  it "resets startup state if max_id raises so subsequent start and stop succeed" do
    fail_once = true
    flaky_db = Object.new
    flaky_db.define_singleton_method(:[]) do |name|
      if fail_once
        fail_once = false
        bad = Object.new
        bad.define_singleton_method(:get) { |_expr| raise Sequel::Error, "temporary" }
        bad
      else
        DB[name]
      end
    end

    flaky = described_class.new(
      db: flaky_db, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
      on_message: ->(_broadcast) {}, polling_interval: 0.01, batch_size: 10,
      silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL
    )

    expect { flaky.start }.to raise_error(Sequel::Error, "temporary")
    expect { flaky.start }.not_to raise_error
    expect(flaky.instance_variable_get(:@thread)).to be_alive
    expect { flaky.stop }.not_to raise_error
    expect(flaky.instance_variable_get(:@thread)).to be_nil
  ensure
    flaky&.stop
  end

  it "wakes immediately on stop during error backoff" do
    stub_const("#{described_class}::INITIAL_BACKOFF", 10.0)
    errors = Queue.new
    broken = Object.new
    dataset = Object.new
    dataset.define_singleton_method(:get) { |_expr| 0 }
    dataset.define_singleton_method(:where) { |*_args| raise Sequel::Error, "down" }
    broken.define_singleton_method(:[]) { |_table| dataset }
    failing = described_class.new(
      db: broken, table: table, hashes: -> { hashes }, streams: ->(_hash) { nil },
      on_message: ->(_broadcast) {}, polling_interval: 10.0, batch_size: 10,
      silence_polling: true,
      instrumenter: Object.new.tap { |obj| obj.define_singleton_method(:instrument) { |*args| errors << args } }
    )
    failing.start
    expect(errors.pop(timeout: 2)).not_to be_nil

    started_stop = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    failing.stop
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_stop
    expect(elapsed).to be < 1.0
  ensure
    failing&.stop
  end

  it "continues polling even when the injected monotonic clock is frozen" do
    frozen_ticks = Queue.new
    frozen = described_class.new(
      db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
      on_message: ->(_broadcast) {}, polling_interval: 0.01, batch_size: 10,
      silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL,
      monotonic: -> { 0.0 }
    )
    allow(frozen).to receive(:tick).and_wrap_original do |original, *args|
      original.call(*args)
    ensure
      frozen_ticks << true
    end

    frozen.start
    2.times { expect(frozen_ticks.pop(timeout: 2)).to be(true) }
  ensure
    frozen&.stop
  end
end
