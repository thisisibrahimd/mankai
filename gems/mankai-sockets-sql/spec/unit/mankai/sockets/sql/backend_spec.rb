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
    subject(:backend) do
      described_class.new(
        db: DB, table: table, clock: clock, instrumenter: instrumenter,
        options: Mankai::Sockets::SQL::Options.call(trim: :inline, trim_every: 10_000, late_commit_window: window),
        quiet_db: DB
      )
    end

    before { skip "SQLite commits in id order" if DB.database_type == :sqlite }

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

    context "when within late_commit_window" do
      let(:window) { 5 }

      it "delivers both messages once, in commit order" do
        expect(publish_out_of_order(0.5)).to eq(%w[b a])
      end
    end

    context "when after late_commit_window" do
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

  def build_backend(db: DB, quiet_db: nil, backend_instrumenter: instrumenter, **option_overrides)
    described_class.new(
      db: db, table: table, clock: clock, instrumenter: backend_instrumenter,
      options: Mankai::Sockets::SQL::Options.call({trim: :thread, trim_every: 10_000}.merge(option_overrides)),
      quiet_db: quiet_db
    )
  end

  def capture_quiet_copies
    copies = []
    allow(Mankai::Sockets::SQL::Factory).to receive(:quiet_copy).and_wrap_original do |original, *args|
      copy = original.call(*args)
      allow(copy).to receive(:disconnect).and_call_original
      copies << copy
      copy
    end
    copies
  end

  def expect_delivery(target, body: "recovered")
    received = []
    target.subscribe("chat:1", ->(message) { received << JSON.parse(message.payload)["body"] })
    ticks = observe_ticks(target)
    target.publish("chat:1", JSON.generate(body: body))
    wait_ticks(ticks)
    expect(received).to eq([body])
  end

  describe "#start failure rollback and retry safety" do
    it "recovers and delivers broadcasts after Factory.quiet_copy fails on first start" do
      target = build_backend(silence_polling: true)
      attempts = 0
      allow(Mankai::Sockets::SQL::Factory).to receive(:quiet_copy).and_wrap_original do |original, *args|
        attempts += 1
        raise Sequel::DatabaseConnectionError, "pool down" if attempts == 1

        original.call(*args)
      end

      expect { target.start }.to raise_error(Sequel::DatabaseConnectionError, "pool down")
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil
      expect(target.instance_variable_get(:@trimmer).instance_variable_get(:@thread)).to be_nil

      target.start
      expect_delivery(target)
    ensure
      target&.stop
    end

    it "rolls back owned quiet_copy and retries cleanly when listener.start fails" do
      target = build_backend(silence_polling: true)
      copies = capture_quiet_copies
      attempts = 0
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        attempts += 1
        allow(listener).to receive(:start).and_raise(Sequel::DatabaseError, "max_id failed") if attempts == 1
        listener
      end

      expect { target.start }.to raise_error(Sequel::DatabaseError, "max_id failed")
      expect(copies.size).to eq(1)
      expect(copies.first).to have_received(:disconnect).once
      expect(copies.first.pool.size).to eq(0)
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil
      expect(target.instance_variable_get(:@trimmer).instance_variable_get(:@thread)).to be_nil

      target.start
      expect(copies.size).to eq(2)
      expect_delivery(target)
    ensure
      target&.stop
    end

    it "stops the started listener and disconnects owned quiet_copy when trimmer.start fails" do
      target = build_backend(silence_polling: true)
      copies = capture_quiet_copies
      listeners = []
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        allow(listener).to receive(:stop).and_call_original
        listeners << listener
        listener
      end

      trimmer = target.instance_variable_get(:@trimmer)
      attempts = 0
      allow(trimmer).to receive(:start).and_wrap_original do |original, *args|
        attempts += 1
        raise ThreadError, "cannot spawn" if attempts == 1

        original.call(*args)
      end

      expect { target.start }.to raise_error(ThreadError, "cannot spawn")
      expect(listeners.size).to eq(1)
      expect(listeners.first).to have_received(:stop)
      expect(listeners.first.instance_variable_get(:@thread)).to be_nil
      expect(copies.first).to have_received(:disconnect).once
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil

      target.start
      expect_delivery(target)
    ensure
      target&.stop
    end

    it "preserves the original startup error and instruments cleanup errors during rollback" do
      errors = []
      spy_instrumenter = instance_double(Mankai::Sockets::Instrumenter)
      allow(spy_instrumenter).to receive(:instrument) do |event, **payload|
        errors << [event, payload[:exception]]
      end

      target = build_backend(silence_polling: true, backend_instrumenter: spy_instrumenter)
      copies = []
      allow(Mankai::Sockets::SQL::Factory).to receive(:quiet_copy).and_wrap_original do |original, *args|
        copy = original.call(*args)
        copies << copy
        if copies.size == 1
          allow(copy).to receive(:disconnect).and_wrap_original do |orig_disconnect|
            orig_disconnect.call
            raise Sequel::Error, "disconnect boom"
          end
        end
        copy
      end

      attempts = 0
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        attempts += 1
        allow(listener).to receive(:start).and_raise(Sequel::DatabaseError, "original failure") if attempts == 1
        listener
      end

      expect { target.start }.to raise_error(Sequel::DatabaseError, "original failure")
      expect(errors.map(&:first)).to eq([:error])
      expect(errors.first.last).to be_a(Sequel::Error).and have_attributes(message: "disconnect boom")
      expect(target.instance_variable_get(:@pid)).to be_nil

      target.start
      expect_delivery(target)
    ensure
      target&.stop
    end

    it "does not disconnect an injected quiet_db when start fails" do
      injected_db = Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS)
      injected_db.test_connection
      allow(injected_db).to receive(:disconnect).and_call_original
      allow(DB).to receive(:disconnect).and_call_original

      target = build_backend(quiet_db: injected_db)
      attempts = 0
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        attempts += 1
        allow(listener).to receive(:start).and_raise(Sequel::DatabaseError, "boom") if attempts == 1
        listener
      end

      expect { target.start }.to raise_error(Sequel::DatabaseError, "boom")
      expect(injected_db).not_to have_received(:disconnect)
      expect(DB).not_to have_received(:disconnect)
      expect(target.instance_variable_get(:@quiet_db)).to equal(injected_db)
      expect(injected_db.test_connection).to be(true)

      target.start
      expect_delivery(target)
    ensure
      target&.stop
      injected_db&.disconnect
    end

    it "does not disconnect the shared app database when start fails with silence_polling: false" do
      allow(DB).to receive(:disconnect).and_call_original
      target = build_backend(silence_polling: false)
      attempts = 0
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        attempts += 1
        allow(listener).to receive(:start).and_raise(Sequel::DatabaseError, "boom") if attempts == 1
        listener
      end

      expect { target.start }.to raise_error(Sequel::DatabaseError, "boom")
      expect(DB).not_to have_received(:disconnect)

      target.start
      expect_delivery(target)
    ensure
      target&.stop
    end
  end

  describe "#start concurrency and lock-free I/O" do
    it "does not hold @mutex across build_quiet_db" do
      target = build_backend(silence_polling: true, trim: :inline)
      entered = Queue.new
      release = Queue.new
      noop = ->(_message) {}

      allow(Mankai::Sockets::SQL::Factory).to receive(:quiet_copy).and_wrap_original do |original, *args|
        target.subscribe("hook:quiet", noop)
        target.unsubscribe("hook:quiet", noop)
        entered << :ok
        release.pop
        original.call(*args)
      end

      starter = Thread.new { target.start }
      expect(entered.pop(timeout: 2)).to eq(:ok)

      done = Queue.new
      sub_thread = Thread.new do
        target.subscribe("chat:1", noop)
        target.unsubscribe("chat:1", noop)
        done << :ok
      end
      expect(done.pop(timeout: 2)).to eq(:ok)
      sub_thread.join

      release << :go
      starter.join
      expect(target.instance_variable_get(:@pid)).to eq(Process.pid)
    ensure
      release << :go
      starter&.join
      target&.stop
    end

    it "does not hold @mutex across listener.start" do
      target = build_backend(quiet_db: DB, trim: :inline)
      entered = Queue.new
      release = Queue.new
      noop = ->(_message) {}

      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        allow(listener).to receive(:start).and_wrap_original do |orig_start|
          target.subscribe("hook:listener", noop)
          target.unsubscribe("hook:listener", noop)
          entered << :ok
          release.pop
          orig_start.call
        end
        listener
      end

      starter = Thread.new { target.start }
      expect(entered.pop(timeout: 2)).to eq(:ok)

      done = Queue.new
      sub_thread = Thread.new do
        target.subscribe("chat:1", noop)
        target.unsubscribe("chat:1", noop)
        done << :ok
      end
      expect(done.pop(timeout: 2)).to eq(:ok)
      sub_thread.join

      release << :go
      starter.join
      expect(target.instance_variable_get(:@pid)).to eq(Process.pid)
    ensure
      release << :go
      starter&.join
      target&.stop
    end

    it "deduplicates concurrent start calls to a single quiet_copy and listener" do
      target = build_backend(silence_polling: true)
      entered = Queue.new
      release = Queue.new
      quiet_copies = 0
      listeners_built = 0

      allow(Mankai::Sockets::SQL::Factory).to receive(:quiet_copy).and_wrap_original do |original, *args|
        quiet_copies += 1
        entered << :ok
        release.pop
        original.call(*args)
      end
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listeners_built += 1
        original.call(**kwargs)
      end

      thread_a = Thread.new { target.start }
      expect(entered.pop(timeout: 2)).to eq(:ok)

      thread_b = Thread.new { target.start }
      Thread.pass until thread_b.status == "sleep"

      release << :go
      thread_a.join
      thread_b.join

      expect(quiet_copies).to eq(1)
      expect(listeners_built).to eq(1)
      expect_delivery(target)
    ensure
      release << :go
      thread_a&.join
      thread_b&.join
      target&.stop
    end

    it "wakes a waiting concurrent start to retry after the first start fails" do
      target = build_backend(silence_polling: true)
      copies = capture_quiet_copies
      entered = Queue.new
      release = Queue.new
      attempts = 0

      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        attempts += 1
        if attempts == 1
          allow(listener).to receive(:start) do
            entered << :ok
            release.pop
            raise Sequel::DatabaseError, "transient"
          end
        end
        listener
      end

      first_error = nil
      thread_a = Thread.new do
        target.start
      rescue Sequel::DatabaseError => exception
        first_error = exception
      end
      expect(entered.pop(timeout: 2)).to eq(:ok)

      thread_b = Thread.new { target.start }
      Thread.pass until thread_b.status == "sleep"

      release << :go
      thread_a.join
      thread_b.join

      expect(first_error).to be_a(Sequel::DatabaseError).and have_attributes(message: "transient")
      expect(copies.size).to eq(2)
      expect(copies.first).to have_received(:disconnect).once
      expect(target.instance_variable_get(:@pid)).to eq(Process.pid)
      expect_delivery(target)
    ensure
      release << :go
      thread_a&.join
      thread_b&.join
      target&.stop
    end

    it "aborts and rolls back when stop runs while start is in build_quiet_db" do
      target = build_backend(silence_polling: true)
      entered = Queue.new
      release = Queue.new
      copies = []

      allow(Mankai::Sockets::SQL::Factory).to receive(:quiet_copy).and_wrap_original do |original, *args|
        copy = original.call(*args)
        allow(copy).to receive(:disconnect).and_call_original
        copies << copy
        entered << :ok
        release.pop
        copy
      end
      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_call_original

      starter = Thread.new { target.start }
      expect(entered.pop(timeout: 2)).to eq(:ok)

      stopped = Queue.new
      stopper = Thread.new do
        target.stop
        stopped << :ok
      end
      expect(stopped.pop(timeout: 2)).to eq(:ok)
      stopper.join

      release << :go
      starter.join

      expect(copies.first).to have_received(:disconnect).once
      expect(copies.first.pool.size).to eq(0)
      expect(Mankai::Sockets::SQL::Listener).not_to have_received(:new)
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil
    ensure
      release << :go
      starter&.join
      target&.stop
    end

    it "aborts and rolls back listener and quiet_copy when stop runs during listener.start" do
      target = build_backend(silence_polling: true)
      copies = capture_quiet_copies
      entered = Queue.new
      release = Queue.new
      listeners = []

      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        listeners << listener
        allow(listener).to receive(:start).and_wrap_original do |orig_start|
          orig_start.call
          entered << :ok
          release.pop
        end
        listener
      end

      trimmer = target.instance_variable_get(:@trimmer)
      allow(trimmer).to receive(:start).and_call_original

      starter = Thread.new { target.start }
      expect(entered.pop(timeout: 2)).to eq(:ok)

      stopped = Queue.new
      stopper = Thread.new do
        target.stop
        stopped << :ok
      end
      expect(stopped.pop(timeout: 2)).to eq(:ok)
      stopper.join

      release << :go
      starter.join

      expect(listeners.size).to eq(1)
      expect(listeners.first.instance_variable_get(:@thread)).to be_nil
      expect(trimmer).not_to have_received(:start)
      expect(copies.first).to have_received(:disconnect).once
      expect(copies.first.pool.size).to eq(0)
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil
    ensure
      release << :go
      starter&.join
      target&.stop
    end

    it "aborts and tears down listener, trimmer, and quiet_copy when stop runs late during start" do
      target = build_backend(silence_polling: true)
      copies = capture_quiet_copies
      entered = Queue.new
      release = Queue.new
      listeners = []

      allow(Mankai::Sockets::SQL::Listener).to receive(:new).and_wrap_original do |original, **kwargs|
        listener = original.call(**kwargs)
        listeners << listener
        original_start = listener.method(:start)
        allow(listener).to receive(:start) do
          original_start.call
        end
        listener
      end

      trimmer = target.instance_variable_get(:@trimmer)
      allow(trimmer).to receive(:start).and_wrap_original do |original|
        original.call
        entered << :ok
        release.pop
      end

      starter = Thread.new { target.start }
      expect(entered.pop(timeout: 2)).to eq(:ok)

      stopped = Queue.new
      stopper = Thread.new do
        target.stop
        stopped << :ok
      end
      expect(stopped.pop(timeout: 2)).to eq(:ok)
      stopper.join

      release << :go
      starter.join

      expect(listeners.size).to eq(1)
      expect(listeners.first.instance_variable_get(:@thread)).to be_nil
      expect(trimmer.instance_variable_get(:@thread)).to be_nil
      expect(copies.first).to have_received(:disconnect).once
      expect(copies.first.pool.size).to eq(0)
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil
    ensure
      release << :go
      starter&.join
      target&.stop
    end
  end

  describe "#stop pool and process ownership" do
    it "never disconnects a caller-owned injected quiet_db before start, after start, or on restart" do
      injected_db = Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS)
      injected_db.test_connection
      size_before = injected_db.pool.size
      expect(size_before).to be >= 1
      allow(injected_db).to receive(:disconnect).and_call_original

      target = build_backend(quiet_db: injected_db, trim: :inline)
      target.stop
      expect(injected_db).not_to have_received(:disconnect)

      target.start
      target.stop
      expect(injected_db).not_to have_received(:disconnect)
      expect(injected_db.pool.size).to eq(size_before)
      expect(injected_db.get(1)).to eq(1)

      target.start
      target.stop
      expect(injected_db).not_to have_received(:disconnect)
      expect(target.instance_variable_get(:@quiet_db)).to equal(injected_db)
    ensure
      injected_db&.disconnect
    end

    it "disconnects a backend-owned quiet_copy once and leaves @db connected" do
      copies = capture_quiet_copies
      allow(DB).to receive(:disconnect).and_call_original

      target = build_backend(silence_polling: true, trim: :inline)
      target.start
      owned_db = copies.first
      expect(owned_db).not_to equal(DB)

      target.stop
      expect(owned_db).to have_received(:disconnect).once
      expect(owned_db.pool.size).to eq(0)
      expect(DB).not_to have_received(:disconnect)
      expect(target.instance_variable_get(:@quiet_db)).to be_nil

      target.stop
      expect(owned_db).to have_received(:disconnect).once
    end

    it "drops inherited listener and quiet_db without tearing them down when @pid belongs to another process" do
      copies = capture_quiet_copies
      target = build_backend(silence_polling: true, trim: :inline)
      target.start

      listener = target.instance_variable_get(:@listener)
      owned_db = copies.first
      allow(listener).to receive(:stop).and_call_original

      target.instance_variable_set(:@pid, Process.pid + 99_999)
      target.stop

      expect(listener).not_to have_received(:stop)
      expect(owned_db).not_to have_received(:disconnect)
      expect(target.instance_variable_get(:@pid)).to be_nil
      expect(target.instance_variable_get(:@listener)).to be_nil
      expect(target.instance_variable_get(:@quiet_db)).to be_nil
    ensure
      listener&.stop
      owned_db&.disconnect
    end
  end
end
