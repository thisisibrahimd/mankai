# frozen_string_literal: true

RSpec.describe "SQL wake-ups" do
  let(:echo_job) { Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| Success() } } }
  let(:log) { StringIO.new }

  def context(instrumenter: Mankai::Jobs::Instrumenter::NULL)
    Mankai::Jobs::Context.new(container: nil, builder: nil, runner: nil, recurring: [], clock: -> { Time.now.utc },
      logger: Logger.new(log), instrumenter: instrumenter)
  end

  def remote_of(backend)
    backend.instance_variable_get(:@wakeup).instance_variable_get(:@remote)
  end

  describe "choosing the mechanism" do
    it "uses the database's mechanism with wakeup: :auto, and only in-process wake-ups with :poll" do
      auto = remote_of(Mankai::Jobs::SQL::Factory.call(context, gateway: DB))
      poll = remote_of(Mankai::Jobs::SQL::Factory.call(context, gateway: DB, wakeup: :poll))

      expected = {sqlite: Mankai::Jobs::SQL::Wakeup::DataVersion, postgres: Mankai::Jobs::SQL::Wakeup::Notify}
      if expected.key?(DB.database_type)
        expect(auto).to be_a(expected[DB.database_type])
      else
        expect(auto).to be_nil
      end
      expect(poll).to be_nil
    end

    it "keeps no global reference to the connections that listeners open" do
      remote = remote_of(Mankai::Jobs::SQL::Factory.call(context, gateway: DB))
      skip "#{DB.database_type} has no cross-process wake-ups" unless remote

      connect = remote.instance_variable_get(:@connect)
      expect { 3.times { connect.call.disconnect } }.not_to change(Sequel::DATABASES, :size)
    end

    it "shares one mechanism between the backend's stores" do
      backend = Mankai::Jobs::SQL::Factory.call(context, gateway: DB)

      expect(backend.store.instance_variable_get(:@wakeup)).to be(backend.process_store.instance_variable_get(:@wakeup))
      expect(backend.store.instance_variable_get(:@wakeup)).to be(backend.instance_variable_get(:@wakeup))
    end

    it "warns and polls on a PostgreSQL connection that can't listen" do
      db = Sequel.mock(host: "postgres")
      remote = remote_of(Mankai::Jobs::SQL::Factory.call(context, gateway: db))

      expect(remote).to be_nil
      expect(log.string).to include("can't LISTEN")
    end

    it "uses no watcher for an in-memory SQLite database" do
      db = Sequel.sqlite

      expect(remote_of(Mankai::Jobs::SQL::Factory.call(context, gateway: db))).to be_nil
    ensure
      db&.disconnect
    end
  end

  describe "the SQLite watcher", if: DB.database_type == :sqlite do
    let(:events) { [] }
    let(:recorder) do
      recorded = events
      Object.new.tap { |o| o.define_singleton_method(:event) { |name, **payload| recorded << [name, payload] } }
    end

    def watcher(connect)
      Mankai::Jobs::SQL::Wakeup::DataVersion.new(connect: connect, interval: 0.01)
        .listener(process_id: 7, events: recorder)
    end

    it "wakes on another connection's commit, and not while the database is idle" do
      wakes = Queue.new
      listener = watcher(-> { Sequel.connect(DATABASE_URL, max_connections: 1) }).start(->(queues) { wakes << queues })
      eventually { listener.healthy? }
      sleep 0.1
      expect(wakes.size).to eq(0)

      DB[tables[:pauses]].insert(queue: "x", created_at: Time.now.utc)
      expect(eventually { wakes.pop(true) rescue nil }).to eq([]) # rubocop:disable Style/RescueModifier
    ensure
      listener&.stop
      DB[tables[:pauses]].delete
    end

    it "reports a lost connection once, reconnects and reports the recovery" do
      attempts = 0
      connect = lambda do
        attempts += 1
        raise Sequel::DatabaseConnectionError, "down" if attempts < 3

        Sequel.connect(DATABASE_URL, max_connections: 1)
      end
      listener = Mankai::Jobs::SQL::Wakeup::DataVersion::Watcher.new(
        connect: connect, process_id: 7, events: recorder, interval: 0.01, min_backoff: 0.01
      ).start(->(_) {})

      eventually { listener.healthy? }
      expect(events).to eq([
        [:wakeup_lost, {process_id: 7, mechanism: :data_version, error: "Sequel::DatabaseConnectionError"}],
        [:wakeup_restored, {process_id: 7, mechanism: :data_version}]
      ])
    ensure
      listener&.stop
    end
  end

  describe "async mode with in-process wake-ups only" do
    it "claims a job that a running job enqueues without waiting for a poll" do
      wakeup = Mankai::Jobs::SQL::Wakeup::Mechanism.new(hub: Mankai::Jobs::SQL::Wakeup::Hub.new)
      enqueuer = nil
      child_done = Queue.new
      parent_saw = Queue.new
      # The parent keeps its thread busy until the child has run, so only a wake-up can start the
      # child: the pool's "a thread is free" wake-up comes too late.
      parent = Class.new(Mankai::Jobs::Job) do
        define_method(:call) { enqueuer.call("jobs.echo") && parent_saw << child_done.pop(timeout: 4) && Success() }
      end
      child = Class.new(Mankai::Jobs::Job) { define_method(:call) { child_done << :done && Success() } }
      stack = build_stack({"jobs.parent" => parent.new, "jobs.echo" => child.new}, wakeup: wakeup)
      enqueuer = stack.enqueuer
      options = Mankai::Jobs::SQL::Options.call(
        heartbeat_interval: 1, shutdown_timeout: 1, wakeup: :poll,
        workers: [{threads: 2, polling_interval: 5}], dispatchers: [{polling_interval: 5}]
      )
      backend = Mankai::Jobs::SQL::Backend.new(store: stack.store, runner: stack.runner, builder: stack.builder,
        logger: null_logger, options: options, wakeup: wakeup)
      stack.enqueuer.call("jobs.parent")
      supervisor = backend.supervisor(mode: :async)

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      thread = Thread.new { supervisor.run }
      eventually(timeout: 8) { stack.store.admin.counts[:finished] == 2 }
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
      expect(parent_saw.pop).to eq(:done)
    ensure
      supervisor&.stop
      thread&.join(10)
    end
  end

  describe "a worker on SQLite", if: DB.database_type == :sqlite do
    it "claims a job enqueued on another connection well before its polling interval" do
      stack = build_stack({"jobs.echo" => echo_job.new})
      wakeup = Mankai::Jobs::SQL::Wakeup::Mechanism.new(
        remote: Mankai::Jobs::SQL::Wakeup::DataVersion.new(connect: -> { Sequel.connect(DATABASE_URL, max_connections: 1) })
      )
      worker = Mankai::Jobs::SQL::Processes::Worker.new(
        store: stack.store, logger: null_logger, queues: ["*"], threads: 1, polling_interval: 5,
        fallback_polling_interval: 5, runner: stack.runner, wakeup: wakeup
      )
      thread = Thread.new { worker.run }
      eventually { worker.instance_variable_get(:@subscription)&.cross_process? }
      sleep 0.2

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      stack.enqueuer.call("jobs.echo")
      eventually(timeout: 4) { stack.store.admin.counts[:finished] == 1 }
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    ensure
      worker&.stop
      thread&.join(10)
    end
  end

  describe "on PostgreSQL", if: DB.database_type == :postgres do
    let(:events) { [] }
    let(:recorder) do
      recorded = events
      Object.new.tap { |o| o.define_singleton_method(:event) { |name, **payload| recorded << [name, payload] } }
    end
    let(:connect) { -> { Sequel.connect(DATABASE_URL, max_connections: 1) } }
    let(:notify) { Mankai::Jobs::SQL::Wakeup::Notify.new(channel: "jobs_ready", connect: connect) }
    let(:stack) do
      build_stack({"jobs.echo" => echo_job.new}, wakeup: Mankai::Jobs::SQL::Wakeup::Mechanism.new(remote: notify))
    end
    let(:heard) { Queue.new }

    def start_listener(**options)
      Mankai::Jobs::SQL::Wakeup::Notify::Receiver.new(
        channel: "jobs_ready", connect: connect, process_id: 7, events: recorder, **options
      ).start(->(queues) { heard << queues }).tap { |listener| eventually { listener.healthy? } }
    end

    it "sends one notification for a batch, when it commits" do
      listener = start_listener
      stack.enqueuer.call_many(Array.new(1000) { |n| ["jobs.echo", {}, {queue: n.even? ? "a" : "b"}] })

      expect(heard.pop(timeout: 5)).to eq(%w[a b])
      expect(heard.pop(timeout: 1.5)).to be_nil
    ensure
      listener&.stop
    end

    it "sends nothing when the transaction rolls back" do
      listener = start_listener
      DB.transaction(rollback: :always) { stack.enqueuer.call("jobs.echo") }

      expect(heard.pop(timeout: 1.5)).to be_nil
    ensure
      listener&.stop
    end

    it "wakes within a fraction of a second of another connection's commit" do
      listener = start_listener
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      stack.enqueuer.call("jobs.echo", {}, queue: "mailers")

      expect(heard.pop(timeout: 5)).to eq(%w[mailers])
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.5
    ensure
      listener&.stop
    end

    it "reports a killed listening connection, reconnects and reports the recovery" do
      listener = start_listener(min_backoff: 0.05)
      pids = DB.fetch("SELECT pid FROM pg_stat_activity WHERE query LIKE 'LISTEN%' AND pid <> pg_backend_pid()").map(:pid)
      pids.each { |pid| DB.get(Sequel.function(:pg_terminate_backend, pid)) }

      eventually { events.map(&:first) == %i[wakeup_lost wakeup_restored] }
      expect(events.first.last).to include(process_id: 7, mechanism: :notify)
      expect(listener.healthy?).to be(true)
      expect(heard.pop(timeout: 1)).to eq([]) # the loss woke the worker for any queue
      stack.enqueuer.call("jobs.echo")
      expect(heard.pop(timeout: 5)).to eq(%w[default])
    ensure
      listener&.stop
    end

    it "keeps payloads short" do
      expect(Mankai::Jobs::SQL::Wakeup::Notify.payload(%w[a b])).to eq("a,b")
      expect(Mankai::Jobs::SQL::Wakeup::Notify.payload(["x" * 7001])).to eq("")
      expect(Mankai::Jobs::SQL::Wakeup::Notify.payload(["a,b"])).to eq("")
      expect(Mankai::Jobs::SQL::Wakeup::Notify.queues("")).to eq([])
    end
  end
end
