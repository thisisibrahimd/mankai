# frozen_string_literal: true

# Edge cases: queue selection, concurrency slots, error storage, options, and worker and
# dispatcher behaviour.
RSpec.describe "SQL backend edge cases" do
  let(:performed) { Queue.new }

  let(:echo) do
    log = performed
    Class.new(Mankai::Jobs::Job) do
      define_method(:call) do |n:, **|
        log << n
        Success()
      end
    end
  end

  let(:limited) do
    Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 1, key: :account_id, duration: 60}
      config.max_attempts = 2
      config.backoff = 10
      config.jitter = 0
      def call(account_id:, fail: false)
        fail ? Failure(:again) : Success()
      end
    end
  end

  let(:stack) { build_stack({"jobs.echo" => echo.new, "jobs.limited" => limited.new}) }
  let(:store) { stack.store }

  def performed_values
    Array.new(performed.size) { performed.pop }
  end

  def worker_id(name = "w")
    store.processes.register(kind: :worker, name: "#{name}-#{rand(1 << 30)}", pid: Process.pid, hostname: "h")
  end

  describe "queue selection" do
    it "treats LIKE wildcards in prefixes literally" do
      stack.enqueuer.call("jobs.echo", {n: 1}, queue: "a_b")
      stack.enqueuer.call("jobs.echo", {n: 2}, queue: "axb")
      stack.enqueuer.call("jobs.echo", {n: 3}, queue: "50%off")
      stack.enqueuer.call("jobs.echo", {n: 4}, queue: "50xoff")

      work_off(stack, queues: ["a_*", "50%*"])
      expect(performed_values).to contain_exactly(1, 3)
    end

    it "skips paused queues with the * wildcard" do
      stack.enqueuer.call("jobs.echo", {n: 1}, queue: "a")
      stack.enqueuer.call("jobs.echo", {n: 2}, queue: "b")
      store.admin.pause("b")

      work_off(stack, queues: ["*"])
      expect(performed_values).to eq([1])
    end

    it "selects a queue matched by several entries once, at its first position" do
      %w[mail_low default mail_high].each_with_index { |queue, n|
        stack.enqueuer.call("jobs.echo", {n: n}, queue: queue)
      }

      work_off(stack, queues: ["mail_high", "default", "mail*"])
      expect(performed_values).to eq([2, 1, 0])
    end

    it "returns nothing for queues without jobs, and for zero capacity" do
      stack.enqueuer.call("jobs.echo", {n: 1})

      expect(store.claim(["nope", "nope*"], 5, worker_id)).to eq([])
      expect(store.claim(["*"], 0, worker_id)).to eq([])
    end
  end

  describe "concurrency" do
    def run_one(process_id, outcome = :ok)
      record = store.claim(["*"], 1, process_id).first
      result = outcome == :ok ? Mankai::Jobs::Outcome.succeeded(nil) : stack.runner.call(record.to_envelope)
      store.finish(record, result)
      record
    end

    it "does not let a job that outlived its lock release the lock a later job acquired" do
      stack.enqueuer.call("jobs.limited", {account_id: 1})
      first = store.claim(["*"], 1, worker_id).first

      stack.clock.advance(61) # the first job's slot expires; maintenance deletes the semaphore
      store.concurrency_maintenance
      stack.enqueuer.call("jobs.limited", {account_id: 1})
      stack.enqueuer.call("jobs.limited", {account_id: 1})
      expect(store.admin.counts).to include(ready: 1, blocked: 1)

      store.finish(first, Mankai::Jobs::Outcome.succeeded(nil)) # the late finisher
      expect(DB[tables[:semaphores]].where(key: "jobs.limited/1").get(:value)).to eq(0)
      expect(store.admin.counts).to include(ready: 1, blocked: 1)
    end

    it "re-acquires a slot when a retried job is dispatched again, recording the new semaphore" do
      stack.enqueuer.call("jobs.limited", {account_id: 1, fail: true})
      stack.enqueuer.call("jobs.limited", {account_id: 1})

      expect(work_off(stack, limit: 1).map(&:status)).to eq([:retry])
      expect(store.admin.counts).to include(ready: 1, scheduled: 1, blocked: 0) # the slot passed to the waiting job
      work_off(stack)

      stack.clock.advance(10)
      store.dispatch_scheduled
      retried = DB[tables[:records]].where(finished_at: nil).first
      expect(retried[:semaphore_id]).to eq(DB[tables[:semaphores]].where(key: "jobs.limited/1").get(:id))
      expect(store.admin.counts).to include(ready: 1)
    end

    it "releases the slot of a job rescued because its process went away" do
      2.times { stack.enqueuer.call("jobs.limited", {account_id: 1}) }
      process_id = worker_id
      store.claim(["*"], 1, process_id)
      DB[tables[:processes]].where(id: process_id).delete

      expect(store.rescue_orphaned_claims).to eq(1)
      # The lost job has an attempt left, so it waits for a retry; its slot passed on.
      expect(store.admin.counts).to include(failed: 0, scheduled: 1, ready: 1, blocked: 0)
    end

    it "releases the slot of a job whose code no longer exists" do
      2.times { stack.enqueuer.call("jobs.limited", {account_id: 1}) }
      gone = build_stack({"jobs.echo" => echo.new}) # same tables, but "jobs.limited" is unknown

      expect(work_off(gone, limit: 1).map(&:status)).to eq([:failed])
      expect(store.admin.counts).to include(failed: 1, ready: 1, blocked: 0)
    end

    it "applies on_conflict: :discard when a scheduled job becomes due" do
      discarding = Class.new(Mankai::Jobs::Job) do
        config.concurrency = {limit: 1, duration: 60, on_conflict: :discard}
        def call(**)
          Success()
        end
      end
      stack = build_stack({"jobs.once" => discarding.new})
      stack.enqueuer.call("jobs.once", {})
      stack.enqueuer.call("jobs.once", {}, wait: 5)

      stack.clock.advance(5)
      stack.store.dispatch_scheduled
      expect(DB[tables[:records]].select_map(:outcome)).to contain_exactly(nil, "discarded")
    end

    it "enqueues in bulk with some jobs blocked" do
      stack.enqueuer.call_many([
        ["jobs.limited", {account_id: 1}], ["jobs.limited", {account_id: 1}],
        ["jobs.limited", {account_id: 2}], ["jobs.echo", {n: 1}]
      ])

      expect(store.admin.counts).to include(ready: 3, blocked: 1)
    end

    it "does not deadlock when concurrent enqueues take the same keys in different orders" do
      keys = (1..6).to_a
      errors = Queue.new
      Array.new(4) { |index|
        Thread.new do
          order = index.even? ? keys : keys.reverse
          5.times { stack.enqueuer.call_many(order.map { ["jobs.limited", {account_id: _1}] }).value! }
        rescue StandardError => exception
          errors << exception
        end
      }.each(&:join)

      expect(errors).to be_empty
      expect(store.admin.counts).to include(ready: 6, blocked: 114)
    end
  end

  describe "failures" do
    it "fits huge error messages and backtraces into the error column" do
      big = Class.new(Mankai::Jobs::Job) {
        def call(**)
          raise(ArgumentError, "x" * 200_000)
        end
      }
      stack = build_stack({"jobs.big" => big.new})
      stack.enqueuer.call("jobs.big", {})
      work_off(stack)

      stored = DB[tables[:failed]].get(:error)
      expect(stored.bytesize).to be <= Mankai::Jobs::SQL::Records::MAX_BYTES
      error = JSON.parse(stored)
      expect(error["class"]).to eq("ArgumentError")
      expect(error["message"]).to start_with("xxx").and end_with("[truncated]")
      expect(error["message"].size).to be > 50_000
    end

    it "stores a stack overflow as a failure" do
      deep = Class.new(Mankai::Jobs::Job) do
        def call(**)
          recurse
        end

        def recurse
          recurse
        end
      end
      stack = build_stack({"jobs.deep" => deep.new})
      stack.enqueuer.call("jobs.deep", {})
      work_off(stack)

      expect(stack.store.admin.failed_jobs.first[:error]).to include("class" => "SystemStackError",
        "message" => "stack level too deep")
    end

    it "lets only one of two racing finishers record the outcome" do
      stack.enqueuer.call("jobs.echo", {n: 1})
      record = store.claim(["*"], 1, worker_id).first

      results = Array.new(2) {
        Thread.new {
          store.finish(record, Mankai::Jobs::Outcome.failed(nil, Mankai::Jobs::ErrorInfo.new("E", "m", [])))
        }
      }.map(&:value)
      expect(results.sort_by { _1 ? 1 : 0 }).to eq([false, true])
      expect(store.admin.counts).to include(failed: 1, claimed: 0)
    end
  end

  describe "options" do
    it "rejects invalid options and fills defaults" do
      expect {
        Mankai::Jobs::SQL::Options.call(in_transaction: :maybe)
      }.to raise_error(Mankai::Jobs::ConfigurationError,
        /in_transaction/)
      expect {
        Mankai::Jobs::SQL::Options.call(workers: [{threads: 0}])
      }.to raise_error(Mankai::Jobs::ConfigurationError, /threads/)
      expect(Mankai::Jobs::SQL::Options.call(workers: [{queues: ["a"]}])[:workers]).to eq(
        [{queues: ["a"], threads: 3, processes: 1, polling_interval: 0.1, fallback_polling_interval: 5.0}]
      )
      expect(Mankai::Jobs::SQL::Options.call({})[:wakeup]).to eq(:auto)
    end

    it "accepts wakeup: :poll and rejects other wake-up values" do
      expect(Mankai::Jobs::SQL::Options.call(wakeup: :poll)[:wakeup]).to eq(:poll)
      expect {
        Mankai::Jobs::SQL::Options.call(wakeup: :redis)
      }.to raise_error(Mankai::Jobs::ConfigurationError, /wakeup.*auto.*poll/)
    end

    it "rejects a fallback polling interval shorter than the polling interval" do
      expect {
        Mankai::Jobs::SQL::Options.call(workers: [{polling_interval: 2, fallback_polling_interval: 1}])
      }.to raise_error(Mankai::Jobs::ConfigurationError, /fallback_polling_interval/)
      expect(Mankai::Jobs::SQL::Options.call(workers: [{fallback_polling_interval: 30}])[:workers].first)
        .to include(fallback_polling_interval: 30.0)
    end

    it "keeps 0.1 configs with a polling interval above the default fallback working" do
      worker = Mankai::Jobs::SQL::Options.call(workers: [{queues: ["low"], polling_interval: 10}])[:workers].first

      expect(worker).to include(polling_interval: 10.0, fallback_polling_interval: 10.0)
    end

    it "warns when the connection pool is smaller than a worker needs" do
      io = StringIO.new
      small = Sequel.connect(DATABASE_URL, max_connections: 2)
      context = Mankai::Jobs::Context.new(container: nil, builder: nil, runner: nil, recurring: [], clock: -> {
        Time.now.utc
      }, logger: Logger.new(io))

      Mankai::Jobs::SQL::Factory.call(context, gateway: small, workers: [{threads: 5}])
      expect(io.string).to include("database pool size too small for worker process pool_size=2 needed=7")
    ensure
      small&.disconnect
    end

    it "warns on SQLite unless connections wait for locks without stalling other threads",
      if: DATABASE_URL.start_with?("sqlite") do
      build = lambda do |**connection_options|
        io = StringIO.new
        db = Sequel.connect(DATABASE_URL, **connection_options)
        context = Mankai::Jobs::Context.new(container: nil, builder: nil, runner: nil, recurring: [],
          clock: -> { Time.now.utc }, logger: Logger.new(io))
        Mankai::Jobs::SQL::Factory.call(context, gateway: db)
        db.disconnect
        io.string
      end

      expect(build.call).to include("busy_handler_timeout")
      expect(build.call(after_connect: ->(conn) { conn.busy_handler_timeout = 5000 })).not_to include("busy_handler")
    end

    it "makes its own polling pool wait for locks without stalling other threads or polluting Sequel::DATABASES",
      if: DATABASE_URL.start_with?("sqlite") do
      source = Sequel.connect(DATABASE_URL)
      before_dbs = Sequel::DATABASES.size
      copy = Mankai::Jobs::SQL::Factory.quiet_copy(source)
      expect(copy.opts[:after_connect]).to be(Mankai::Jobs::SQL::Factory::SQLITE_BUSY_HANDLER)
      expect(Sequel::DATABASES.size).to eq(before_dbs)
    ensure
      copy&.disconnect
      source&.disconnect
    end
  end

  describe "processes" do
    let(:clock) { -> { Time.now.utc } }

    def options(**overrides)
      Mankai::Jobs::SQL::Options.call(
        {heartbeat_interval: 1, shutdown_timeout: 1, workers: [{queues: ["*"], threads: 2, polling_interval: 0.05}],
         dispatchers: []}.merge(overrides)
      )
    end

    def backend_for(stack, **overrides)
      Mankai::Jobs::SQL::Backend.new(store: stack.store, runner: stack.runner, builder: stack.builder,
        logger: null_logger, options: options(**overrides))
    end

    it "keeps working after job failures, and works off more jobs than it has threads" do
      flaky = Class.new(Mankai::Jobs::Job) {
        def call(n:)
          n.even? ? raise("boom") : Success()
        end
      }
      stack = build_stack({"jobs.flaky" => flaky.new}, clock: clock)
      10.times { |n| stack.enqueuer.call("jobs.flaky", {n: n}) }
      supervisor = backend_for(stack).supervisor(mode: :async)

      thread = Thread.new { supervisor.run }
      eventually { stack.store.admin.counts.values_at(:finished, :failed) == [5, 5] }
      supervisor.stop
      thread.join(10)
      expect(stack.store.admin.counts.values_at(:finished, :failed)).to eq([5, 5])
    end

    it "sleeps the polling interval with free threads, and long when every thread is busy" do
      gate = Queue.new
      slow = Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| gate.pop } }
      stack = build_stack({"jobs.slow" => slow.new}, clock: clock)
      worker = Mankai::Jobs::SQL::Processes::Worker.new(
        store: stack.store, logger: null_logger, queues: ["*"], threads: 1, polling_interval: 0.2, runner: stack.runner
      )
      worker.send(:boot)

      expect(worker.send(:poll)).to eq(0.2)
      stack.enqueuer.call("jobs.slow", {})
      expect(worker.send(:poll)).to eq(Mankai::Jobs::SQL::Processes::Worker::BUSY_SLEEP)
      gate << :go
      eventually { stack.store.admin.counts[:finished] == 1 }
    ensure
      worker&.stop
      worker&.send(:shutdown)
    end

    it "stops a worker whose outcome cannot be recorded, releasing the job" do
      stack = build_stack({"jobs.echo" => echo.new}, clock: clock)
      stack.enqueuer.call("jobs.echo", {n: 1})
      worker = Mankai::Jobs::SQL::Processes::Worker.new(
        store: stack.store, logger: null_logger, queues: ["*"], threads: 1, polling_interval: 0.05, runner: stack.runner
      )
      allow(stack.store).to receive(:finish).and_raise(Sequel::DatabaseDisconnectError, "gone")

      thread = Thread.new { worker.run }
      expect(thread.join(10)).to be_truthy
      expect(stack.store.admin.counts).to include(ready: 1, claimed: 0)
      expect(count(:processes)).to eq(0)
    end

    it "asks the dispatcher to poll again at once after a full batch" do
      stack = build_stack({"jobs.echo" => echo.new}, clock: clock)
      3.times { |n| stack.enqueuer.call("jobs.echo", {n: n}, wait: 0.2) }
      sleep 0.3
      dispatcher = Mankai::Jobs::SQL::Processes::Dispatcher.new(store: stack.store, logger: null_logger,
        polling_interval: 1, batch_size: 2)

      expect(dispatcher.send(:poll)).to eq(0)
      expect(dispatcher.send(:poll)).to eq(1)
      expect(stack.store.admin.counts).to include(ready: 3, scheduled: 0)
    end

    it "does not dispatch a scheduled job twice with concurrent dispatchers" do
      stack = build_stack({"jobs.echo" => echo.new}, clock: clock)
      30.times { |n| stack.enqueuer.call("jobs.echo", {n: n}, wait: 0.2) }
      sleep 0.3

      Array.new(3) { Thread.new { 10.times { stack.store.dispatch_scheduled(batch_size: 4) } } }.each(&:join)
      expect(stack.store.admin.counts).to include(ready: 30, scheduled: 0)
    end

    it "logs and skips a recurring task that cannot be enqueued" do
      io = StringIO.new
      stack = build_stack({"jobs.echo" => echo.new}, clock: clock)
      tasks = Mankai::Jobs::Recurring.build("bad" => {job: "jobs.missing", schedule: "* * * * * *"},
        "good" => {job: "jobs.echo", schedule: "* * * * * *", args: {n: 1}})
      scheduler = Mankai::Jobs::SQL::Processes::Scheduler.new(store: stack.store, logger: Logger.new(io), tasks: tasks,
        builder: stack.builder)

      thread = Thread.new { scheduler.run }
      expect(performed.pop(timeout: 0) || eventually { stack.store.admin.counts[:ready] >= 1 }).to be_truthy
      scheduler.stop
      thread.join(5)
      expect(io.string).to include("recurring task not enqueued task=bad")
    end
  end
end
