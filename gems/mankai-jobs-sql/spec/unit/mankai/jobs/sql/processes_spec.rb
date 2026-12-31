# frozen_string_literal: true

RSpec.describe "SQL processes" do
  let(:performed) { Queue.new }

  let(:job_class) do
    log = performed
    Class.new(Mankai::Jobs::Job) do
      define_method(:call) do |n:|
        log << n
        Success()
      end
    end
  end

  let(:stack) { build_stack({"jobs.echo" => job_class.new}, clock: -> { Time.now.utc }) }

  def options(**overrides)
    Mankai::Jobs::SQL::Options.call(
      {
        heartbeat_interval: 1, shutdown_timeout: 2,
        workers: [{queues: ["*"], threads: 2, polling_interval: 0.05}],
        dispatchers: [{polling_interval: 0.05}]
      }.merge(overrides)
    )
  end

  def backend(recurring: [], **overrides)
    Mankai::Jobs::SQL::Backend.new(
      store: stack.store, runner: stack.runner, builder: stack.builder, recurring: recurring,
      logger: null_logger, options: options(**overrides)
    )
  end

  def run_in_thread(supervisor)
    thread = Thread.new { supervisor.run }
    yield
  ensure
    supervisor.stop
    thread.join(10)
  end

  it "runs immediate and scheduled jobs with an async supervisor, then deregisters" do
    supervisor = backend.supervisor(mode: :async)
    stack.enqueuer.call("jobs.echo", {n: 1})
    stack.enqueuer.call("jobs.echo", {n: 2}, wait: 0.3)

    run_in_thread(supervisor) do
      results = [performed.pop(timeout: 10), performed.pop(timeout: 10)]
      expect(results).to eq([1, 2])
      eventually { count(:processes) == 3 } # supervisor, worker, dispatcher
    end

    expect(count(:processes)).to eq(0)
    expect(stack.store.admin.counts).to include(finished: 2)
  end

  it "runs recurring tasks through the scheduler" do
    tasks = Mankai::Jobs::Recurring.build("tick" => {job: "jobs.echo", schedule: "* * * * * *", args: {n: 7}})
    supervisor = backend(recurring: tasks).supervisor(mode: :async)

    run_in_thread(supervisor) do
      expect(performed.pop(timeout: 10)).to eq(7)
    end
    expect(count(:recurring_runs)).to be >= 1
  end

  it "replaces a worker that stops itself" do
    supervisor = backend(dispatchers: []).supervisor(mode: :async, only: [:worker])

    run_in_thread(supervisor) do
      worker_id = eventually { DB[tables[:processes]].where(kind: "worker").get(:id) }
      DB[tables[:processes]].where(id: worker_id).delete # heartbeat notices, the worker stops
      eventually(timeout: 10) { DB[tables[:processes]].where(kind: "worker").exclude(id: worker_id).count == 1 }
    end
  end

  it "runs a forking supervisor's database timers under the lock it forks with" do
    supervisor = backend.supervisor(mode: :fork)
    fork_lock = supervisor.instance_variable_get(:@children).instance_variable_get(:@fork_lock)
    expect(supervisor.send(:timer_work) { fork_lock.owned? }).to be(true)
  end

  it "runs forked processes and stops them gracefully", if: Process.respond_to?(:fork) do
    stack.enqueuer.call("jobs.echo", {n: 1})
    DB.disconnect # never share connections across fork
    pid = fork do
      backend.run(mode: :fork)
      exit!(0)
    end

    eventually(timeout: 15) { stack.store.admin.counts[:finished] == 1 }
    eventually { count(:processes) == 3 }
    Process.kill("TERM", pid)
    _, status = Process.wait2(pid)

    expect(status.success?).to be(true)
    expect(count(:processes)).to eq(0)
  end

  it "fails the jobs of a forked worker that is killed mid-job", if: Process.respond_to?(:fork) do
    slow = Class.new(Mankai::Jobs::Job) {
      def call(**)
        Queue.new.pop
      end
    }
    stack = build_stack({"jobs.slow" => slow.new}, clock: -> { Time.now.utc })
    backend = Mankai::Jobs::SQL::Backend.new(
      store: stack.store, runner: stack.runner, builder: stack.builder, logger: null_logger,
      options: options(dispatchers: [])
    )
    stack.enqueuer.call("jobs.slow", {})

    DB.disconnect # never share connections across fork
    pid = fork do
      backend.run(mode: :fork)
      exit!(0)
    end

    worker = eventually(timeout: 15) {
      stack.store.admin.counts[:claimed] == 1 && DB[tables[:processes]].where(kind: "worker").first
    }
    Process.kill("KILL", worker[:pid])
    failed = eventually(timeout: 15) { stack.store.admin.failed_jobs.first }
    expect(failed[:error]["class"]).to eq("Mankai::Jobs::ProcessExitError")

    Process.kill("TERM", pid)
    Process.wait(pid)
  end
end
