# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Backend do
  subject(:backend) do
    described_class.new(
      db: DB, table: table, clock: clock, instrumenter: instrumenter,
      options: Mankai::Sockets::SQL::Options.call(trim: :inline, trim_every: 10_000),
      quiet_db: DB
    )
  end

  let(:table) { described_class::DEFAULT_TABLE }
  let(:clock) { SQLSocketsSpecHelpers::FakeClock.new }
  let(:instrumenter) { Mankai::Sockets::Instrumenter::NULL }

  before { DB[table].delete }

  it_behaves_like "a mankai-sockets backend"

  def observe_ticks(target = backend)
    ticks = Queue.new
    listener = target.instance_variable_get(:@listener)
    allow(listener).to receive(:tick).and_wrap_original do |original, *args|
      original.call(*args)
    ensure
      ticks << true
    end
    ticks
  end

  def wait_ticks(ticks, count = 2)
    ticks.clear
    count.times { expect(ticks.pop(timeout: 2)).to be(true) }
  end

  it "does not replay messages written before the listener started" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    backend.publish("chat:1", JSON.generate(body: "old"))
    backend.start
    wait_ticks(observe_ticks)
    expect(received).to be_empty
  ensure
    backend.stop
  end

  it "never delivers a colliding hash from another stream" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    backend.start
    ticks = observe_ticks
    hash = described_class.stream_hash("chat:1")
    DB[table].insert(
      stream_hash: hash, stream: "collision", payload: JSON.generate(body: "no"),
      created_at: clock.call
    )
    DB[table].insert(
      stream_hash: hash, stream: "chat:1", payload: JSON.generate(body: "yes"),
      created_at: clock.call
    )
    wait_ticks(ticks)
    expect(received.map { |message| JSON.parse(message.payload)["body"] }).to eq(["yes"])
  ensure
    backend.stop
  end

  it "delivers to both streams when their hashes collide" do
    allow(described_class).to receive(:stream_hash).and_return(7)
    received = []
    backend.subscribe("chat:1", ->(message) { received << [:one, message.stream] })
    backend.subscribe("chat:2", ->(message) { received << [:two, message.stream] })
    backend.start
    ticks = observe_ticks
    backend.publish("chat:1", "{}")
    backend.publish("chat:2", "{}")
    wait_ticks(ticks)
    expect(received).to contain_exactly([:one, "chat:1"], [:two, "chat:2"])
  ensure
    backend.stop
  end

  it "hashes stream names on subscribe, not on every poll" do
    allow(described_class).to receive(:stream_hash).and_call_original
    backend.subscribe("chat:1", ->(_message) {})
    backend.subscribe("chat:2", ->(_message) {})
    backend.start
    ticks = observe_ticks
    calls = 0
    allow(described_class).to receive(:stream_hash) do |name|
      calls += 1
      Digest::SHA256.digest(name.to_s).unpack1("q>")
    end
    5.times do
      DB[table].insert(
        stream_hash: Digest::SHA256.digest("chat:1").unpack1("q>"), stream: "chat:1", payload: "{}",
        created_at: clock.call
      )
    end
    wait_ticks(ticks)
    expect(calls).to eq(0)
  ensure
    backend.stop
  end

  it "never delivers a message published inside a rolled-back transaction" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    backend.start
    ticks = observe_ticks
    DB.transaction do
      backend.publish("chat:1", JSON.generate(body: "rolled back"))
      raise Sequel::Rollback
    end
    wait_ticks(ticks)
    expect(received).to be_empty
  ensure
    backend.stop
  end

  describe "transactions that commit out of id order" do
    # SQLite serializes writers, so a transaction holding a lower id blocks the other publish
    # until it commits, and rows always commit in id order there.
    before { skip "SQLite commits in id order" if DB.database_type == :sqlite }

    subject(:backend) do
      described_class.new(
        db: DB, table: table, clock: clock, instrumenter: instrumenter,
        options: Mankai::Sockets::SQL::Options.call(trim: :inline, trim_every: 10_000, late_commit_window: window),
        quiet_db: DB
      )
    end

    let(:other_db) { Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS) }
    let(:publisher) do
      described_class.new(
        db: other_db, table: table, clock: clock, instrumenter: instrumenter,
        options: Mankai::Sockets::SQL::Options.call(trim: :inline, trim_every: 10_000), quiet_db: other_db
      )
    end

    after { other_db.disconnect }

    def attach_fake_monotonic(target = backend)
      now = [0.0]
      listener = target.instance_variable_get(:@listener)
      listener.instance_variable_set(:@monotonic, -> { now[0] })
      listener.instance_variable_set(:@marks, [[0.0, listener.instance_variable_get(:@mark)]])
      now
    end

    # Publishes "a" in a transaction on another connection, publishes "b" and lets the listener
    # deliver it, then advances the listener's monotonic clock by `delay` seconds before committing "a".
    def publish_out_of_order(delay)
      received = []
      backend.subscribe("chat:1", ->(message) { received << JSON.parse(message.payload)["body"] })
      backend.start
      monotonic_now = attach_fake_monotonic
      ticks = observe_ticks
      commit = publish_in_open_transaction("a")
      backend.publish("chat:1", JSON.generate(body: "b"))
      wait_ticks(ticks)
      monotonic_now[0] += delay
      wait_ticks(ticks)
      commit.call
      wait_ticks(ticks)
      received
    ensure
      backend.stop
    end

    # Publishes on the other connection inside a transaction that stays open until the returned
    # callable commits it.
    def publish_in_open_transaction(body)
      inserted = Queue.new
      commit = Queue.new
      thread = Thread.new do
        other_db.transaction do
          publisher.publish("chat:1", JSON.generate(body: body))
          inserted << true
          commit.pop
        end
      end
      inserted.pop
      -> { commit << true and thread.join }
    end

    context "within late_commit_window" do
      let(:window) { 5 }

      it "delivers both messages once, in commit order" do
        expect(publish_out_of_order(0.5)).to eq(%w[b a])
      end
    end

    context "after late_commit_window" do
      let(:window) { 0.2 }

      it "doesn't deliver the late message" do
        expect(publish_out_of_order(1)).to eq(%w[b])
      end
    end
  end

  it "stops while a poll is reading the watched streams" do
    backend.subscribe("chat:1", ->(_message) {})
    backend.start
    listener = backend.instance_variable_get(:@listener)
    hashes = listener.instance_variable_get(:@hashes)
    polling = Queue.new
    release = Queue.new
    paused = false
    listener.instance_variable_set(:@hashes, lambda do
      unless paused
        paused = true
        polling << true
        release.pop
      end
      hashes.call
    end)
    polling.pop
    stopper = Thread.new { backend.stop }
    Thread.pass until stopper.status == "sleep"
    release << true
    stopper.join
    expect(listener.instance_variable_get(:@thread)).to be_nil
  end

  it "joins its threads on stop" do
    backend.start
    thread = backend.instance_variable_get(:@listener).instance_variable_get(:@thread)
    backend.stop
    expect(thread).not_to be_alive
  end

  it "releases @mutex before running inline trim so subscribe is not blocked" do
    inline_backend = described_class.new(
      db: DB, table: table, clock: -> { Time.now.utc },
      instrumenter: Mankai::Sockets::Instrumenter::NULL,
      options: Mankai::Sockets::SQL::Options.call(trim: :inline, trim_every: 1, retention: 60)
    )
    in_trim = Queue.new
    release_trim = Queue.new
    trimmer = inline_backend.instance_variable_get(:@trimmer)
    trimmer.define_singleton_method(:delete_old) do
      in_trim << :trimming
      release_trim.pop
      0
    end

    pub_thread = Thread.new { inline_backend.publish("chat:1", "{}") }
    in_trim.pop

    subscribed = Queue.new
    sub_thread = Thread.new do
      inline_backend.subscribe("chat:2", ->(_msg) {})
      subscribed << :ok
    end
    expect(subscribed.pop).to eq(:ok)

    release_trim << :go
    pub_thread.join
    sub_thread.join
  end

  it "defers quiet_copy until start and never disconnects the app database on stop" do
    Dir.mktmpdir do |dir|
      app_db = Sequel.sqlite(File.join(dir, "sockets_test.sqlite3"))
      Mankai::Sockets::SQL::Migration.apply(app_db)
      context = Mankai::Sockets::Context.new(
        container: nil, clock: -> { Time.now.utc }, logger: nil,
        instrumenter: Mankai::Sockets::Instrumenter::NULL, executor_threads: 1
      )

      lazy_backend = Mankai::Sockets::SQL::Factory.call(context, gateway: app_db, silence_polling: true)
      expect(lazy_backend.instance_variable_get(:@quiet_db)).to be_nil

      app_db.test_connection
      size_before = app_db.pool.size
      shared_backend = Mankai::Sockets::SQL::Factory.call(context, gateway: app_db, silence_polling: false)
      shared_backend.start
      shared_backend.stop
      expect(app_db.pool.size).to eq(size_before)
    ensure
      app_db&.disconnect
    end
  end
end
