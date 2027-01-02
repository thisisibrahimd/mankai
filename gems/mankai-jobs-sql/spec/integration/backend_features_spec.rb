# frozen_string_literal: true

require "dry/monitor"

RSpec.describe "SQL backend features" do
  let(:clock) { -> { Time.now.utc } }

  def options(**overrides)
    Mankai::Jobs::SQL::Options.call(
      {heartbeat_interval: 1, shutdown_timeout: 1, workers: [{queues: ["*"], threads: 2, polling_interval: 0.05}],
       dispatchers: [{polling_interval: 0.05}]}.merge(overrides)
    )
  end

  def backend_for(stack, recurring: [], **overrides)
    Mankai::Jobs::SQL::Backend.new(
      store: stack.store, runner: stack.runner, builder: stack.builder, recurring: recurring,
      logger: null_logger, options: options(**overrides)
    )
  end

  def run_supervisor(supervisor)
    thread = Thread.new { supervisor.run }
    yield
  ensure
    supervisor.stop
    thread.join(10)
  end

  describe "metadata" do
    it "keeps per-rule retry counters across runs" do
      timeout = Class.new(StandardError) {
        def self.name
          "SlowError"
        end
      }
      job = Class.new(Mankai::Jobs::Job) do
        config.jitter = 0
        retry_on timeout, attempts: 3, wait: 5
        define_method(:call) { |**| raise timeout }
      end
      stack = build_stack({"jobs.slow" => job.new})
      stack.enqueuer.call("jobs.slow", {})

      3.times do
        work_off(stack)
        stack.clock.advance(5)
        stack.store.dispatch_scheduled
      end

      record = DB[tables[:records]].first
      expect(JSON.parse(record[:metadata])).to eq("retries" => {"SlowError" => 3})
      expect(stack.store.admin.counts).to include(failed: 1)
    end

    it "stores metadata added at enqueue" do
      job = Class.new(Mankai::Jobs::Job) do
        before_enqueue { |envelope| envelope.with(metadata: {"locale" => "de"}) }
        def call(**)
          nil
        end
      end
      stack = build_stack({"jobs.x" => job.new})
      stack.enqueuer.call("jobs.x", {})

      expect(Mankai::Jobs::SQL::Record.new(DB[tables[:records]].first).to_envelope.metadata).to eq("locale" => "de")
    end
  end

  describe "resumable jobs" do
    it "pauses when the worker stops, keeps the cursor, and does not use an attempt" do
      done = Queue.new
      job = Class.new(Mankai::Jobs::Job) do
        define_method(:call) do |items:, steps:|
          steps.step(:process, start: 0) do |step|
            (step.cursor...items).each do |i|
              sleep 0.05
              done << i
              step.advance!(i + 1)
            end
          end
        end
      end
      stack = build_stack({"jobs.long" => job.new}, clock: clock)
      stack.enqueuer.call("jobs.long", {items: 200})

      supervisor = backend_for(stack, dispatchers: []).supervisor(mode: :async, only: [:worker])
      run_supervisor(supervisor) { 3.times { done.pop(timeout: 5) } }

      record = DB[tables[:records]].first
      progress = JSON.parse(record[:metadata])["steps"]
      expect(record[:attempts]).to eq(0)
      expect(progress["current"]).to eq("process")
      expect(progress["cursor"]).to be_between(3, 199)
      expect(stack.store.admin.counts).to include(scheduled: 1, claimed: 0, failed: 0)
    end
  end

  describe "queues" do
    let(:job) {
      Class.new(Mankai::Jobs::Job) {
        config.concurrency = {limit: 1, duration: 60}
        def call(**)
          nil
        end
      }
    }
    let(:free) {
      Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }
    }
    let(:stack) { build_stack({"jobs.limited" => job.new, "jobs.free" => free.new}) }

    it "reports size, latency and pauses" do
      stack.enqueuer.call("jobs.free", {}, queue: "a")
      stack.clock.advance(30)
      stack.enqueuer.call("jobs.free", {}, queue: "a")
      stack.enqueuer.call("jobs.free", {}, queue: "b")
      stack.store.admin.pause("idle")

      expect(stack.backend.queues).to eq([
        {name: "a", size: 2, latency: 30, paused: false},
        {name: "b", size: 1, latency: 0, paused: false},
        {name: "idle", size: 0, latency: 0, paused: true}
      ])
    end

    it "clears a queue and releases the concurrency slots of the deleted jobs" do
      stack.enqueuer.call("jobs.limited", {}, queue: "a")
      stack.enqueuer.call("jobs.limited", {}, queue: "b")
      expect(stack.store.admin.counts).to include(ready: 1, blocked: 1)

      expect(stack.backend.clear_queue("a")).to eq(1)
      expect(stack.store.admin.counts).to include(ready: 1, blocked: 0)
      expect(stack.backend.queues.map { _1[:name] }).to eq(["b"])
    end
  end

  describe "recurring tasks added at runtime" do
    let(:performed) { Queue.new }
    let(:job) do
      log = performed
      Class.new(Mankai::Jobs::Job) { define_method(:call) { |n:| log << n } }
    end

    it "validates, schedules and unschedules tasks" do
      stack = build_stack({"jobs.tick" => job.new})

      expect(stack.backend.schedule_recurring("tick", job: "jobs.tick", schedule: "every 5 minutes",
        args: {n: 1})).to be(true)
      expect {
        stack.backend.schedule_recurring("tick", job: "jobs.tick",
          schedule: "* * * * *")
      }.to raise_error(Mankai::Jobs::ConfigurationError, /already/)
      expect {
        stack.backend.schedule_recurring("bad", job: "jobs.tick",
          schedule: "whenever")
      }.to raise_error(Mankai::Jobs::ConfigurationError, /whenever/)
      expect(stack.store.recurring_tasks.definitions).to eq("tick" => {job: "jobs.tick", schedule: "every 5 minutes",
                                                                       args: {"n" => 1}})
      expect(stack.backend.unschedule_recurring("tick")).to be(true)
      expect(stack.backend.unschedule_recurring("tick")).to be(false)
    end

    it "runs them with the scheduler, picking up changes" do
      stack = build_stack({"jobs.tick" => job.new}, clock: clock)
      backend = backend_for(stack, dynamic_recurring_tasks: true, recurring_reload_interval: 1)

      run_supervisor(backend.supervisor(mode: :async)) do
        eventually { count(:processes) == 4 } # supervisor, worker, dispatcher, scheduler
        backend.schedule_recurring("tick", job: "jobs.tick", schedule: "* * * * * *", args: {n: 7})
        expect(performed.pop(timeout: 10)).to eq(7)
      end
    end
  end

  describe "lifecycle hooks" do
    it "calls hooks in each process, and survives hooks that raise" do
      calls = Queue.new
      stack = build_stack({"jobs.x" => Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new}, clock: clock)
      hooks = {
        supervisor_start: ->(process) { calls << [:supervisor_start, process.kind] },
        worker_start: [->(process) { calls << [:worker_start, process.id.is_a?(Integer)] }, ->(_) {
          raise "broken hook"
        }],
        worker_stop: ->(process) { calls << [:worker_stop, process.kind] }
      }

      run_supervisor(backend_for(stack, dispatchers: [], hooks: hooks).supervisor(mode: :async)) do
        eventually { calls.size >= 2 }
      end
      eventually { calls.size >= 3 }

      expect(Array.new(calls.size) {
        calls.pop
      }).to contain_exactly([:supervisor_start, "supervisor"], [:worker_start, true], [:worker_stop, "worker"])
    end

    it "rejects unknown hooks" do
      expect { options(hooks: {on_start: ->(_) {}}) }.to raise_error(Mankai::Jobs::ConfigurationError, /on_start/)
    end
  end

  describe "quiet polling" do
    it "defers allocating the quiet polling pool until worker processes need it" do
      io = StringIO.new
      app_db = Sequel.connect(DATABASE_URL, max_connections: 10, logger: Logger.new(io))
      context = Mankai::Jobs::Context.new(
        builder: nil, runner: nil, clock: clock, logger: null_logger
      )

      allow(Mankai::Jobs::SQL::Factory).to receive(:quiet_copy)
      backend = Mankai::Jobs::SQL::Factory.call(context, gateway: app_db)
      backend.close
      expect(Mankai::Jobs::SQL::Factory).not_to have_received(:quiet_copy)
    ensure
      app_db&.disconnect
    end

    it "gives worker processes their own connection pool, without the app's loggers" do
      io = StringIO.new
      app_db = Sequel.connect(DATABASE_URL, max_connections: 10, logger: Logger.new(io))
      context = Mankai::Jobs::Context.new(
        builder: nil, runner: nil, clock: clock, logger: null_logger
      )

      backend = Mankai::Jobs::SQL::Factory.call(context, gateway: app_db)
      expect(backend.process_store.db).not_to equal(app_db)
      backend.process_store.claim(["*"], 5, 1)
      expect(io.string).not_to include("jobs_ready")
      app_db[tables[:ready]].count
      expect(io.string).to include("jobs_ready")

      loud = Mankai::Jobs::SQL::Factory.call(context, gateway: app_db, silence_polling: false)
      expect(loud.process_store).to equal(loud.store)
    ensure
      backend&.close
      app_db&.disconnect
    end
  end

  describe "fork boot timeout", if: Process.respond_to?(:fork) do
    it "kills and replaces a child that does not register in time" do
      marker = File.join(Dir.tmpdir, "mankai-jobs-boot-#{Process.pid}-#{rand(1 << 30)}")
      stack = build_stack({"jobs.x" => Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new}, clock: clock)
      build = lambda do |_spec, supervisor_id:|
        # The first child hangs before registering; its replacement boots normally.
        unless File.exist?(marker)
          File.write(marker, "")
          sleep 60
        end
        Mankai::Jobs::SQL::Processes::Dispatcher.new(store: stack.store, logger: null_logger, polling_interval: 0.1,
          supervisor_id: supervisor_id, heartbeat_interval: 1)
      end
      supervisor = Mankai::Jobs::SQL::Supervisor.new(
        specs: [Mankai::Jobs::SQL::Supervisor::Spec.new(:dispatcher, {})], build: build, mode: :fork,
        fork_boot_timeout: 1, store: stack.store, logger: null_logger, heartbeat_interval: 1
      )

      DB.disconnect
      pid = fork do
        supervisor.run_with_signals
        exit!(0)
      end

      eventually(timeout: 15) { DB[tables[:processes]].where(kind: "dispatcher").count == 1 }
      expect(File.exist?(marker)).to be(true)
      Process.kill("TERM", pid)
      Process.wait(pid)
      expect(count(:processes)).to eq(0)
    ensure
      File.delete(marker) if marker && File.exist?(marker)
    end
  end

  describe "events" do
    it "registers every event when the backend is built, so subscribers need not wait for one to fire" do
      notifications = Dry::Monitor::Notifications.new(:test)
      context = Mankai::Jobs::Context.new(
        container: nil, builder: nil, runner: nil, clock: -> { Time.now.utc }, logger: null_logger,
        instrumenter: Mankai::Jobs::Instrumenter.new(notifications)
      )
      Mankai::Jobs::SQL.backend(gateway: DB).call(context)

      %w[claim release_claims rescue_claims fail_claims dispatch_scheduled prune_processes enqueue_recurring apply_retention
         output_dropped wakeup_lost wakeup_restored].each do |name|
        expect { notifications.subscribe(:"mankai.jobs.sql.#{name}") { nil } }.not_to raise_error
      end
    end

    it "publishes claim, dispatch, release and recurring events" do
      notifications = Dry::Monitor::Notifications.new(:test)
      instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
      events = []
      %i[claim dispatch_scheduled release_claims enqueue_recurring].each do |name|
        id = instrumenter.event_id(:"sql.#{name}")
        notifications.register_event(id)
        notifications.subscribe(id) { |event| events << [name, event.payload.except(:process_id, :run_at)] }
      end
      stack = build_stack({"jobs.x" => Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new}, instrumenter: instrumenter)

      stack.enqueuer.call("jobs.x", {}, wait: 5)
      stack.enqueuer.call("jobs.x", {})
      stack.clock.advance(5)
      stack.store.dispatch_scheduled
      process_id = stack.store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      stack.store.claim(["*"], 5, process_id)
      stack.store.release_claims(process_id)
      envelope = stack.builder.call("jobs.x", {}).value!
      2.times {
        stack.store.push_recurring(envelope.with(id: SecureRandom.uuid), task_key: "t", run_at: stack.clock.now)
      }

      expect(events).to eq([
        [:dispatch_scheduled, {size: 1}],
        [:claim, {size: 2}],
        [:release_claims, {size: 2}],
        [:enqueue_recurring, {task: "t", enqueued: true}],
        [:enqueue_recurring, {task: "t", enqueued: false}]
      ])
    end
  end

  describe "the provider" do
    it "builds the SQL backend from Mankai::Jobs::SQL.backend" do
      job = Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new
      db = DB
      container = Class.new(Dry::System::Container) do
        register "jobs.x", job
        register "logger", Logger.new(StringIO.new)
        register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
          configure { |config| config.backend = Mankai::Jobs::SQL.backend(gateway: db, workers: [{threads: 1}]) }
        end
      end
      container.start(:queue)

      expect(container["queue.backend"]).to be_a(Mankai::Jobs::SQL::Backend)
      expect(container["queue.enqueuer"].call("jobs.x")).to be_success
      expect(count(:ready)).to eq(1)
      container.stop(:queue)
    end
  end

  describe "reloading" do
    it "gives each supervisor's workers the reloader it was built with" do
      reloader = Struct.new(:name, :calls) do
        def changed?
          true
        end

        def call
          calls << name
        end
      end
      calls = Queue.new
      backend = backend_for(build_stack({}), dispatchers: [])
      first = backend.supervisor(mode: :async, only: [:worker], reloader: reloader.new(:first, calls))
      backend.supervisor(mode: :async, only: [:worker], reloader: reloader.new(:second, calls))

      run_supervisor(first) { expect(calls.pop(timeout: 5)).to eq(:first) }
    end
  end
end
