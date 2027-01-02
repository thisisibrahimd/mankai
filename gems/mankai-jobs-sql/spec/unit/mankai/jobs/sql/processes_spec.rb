# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Processes do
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
      replaced = eventually(timeout: 10) { DB[tables[:processes]].where(kind: "worker").exclude(id: worker_id).count == 1 }
      expect(replaced).to be(true)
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

  it "keeps supervising after a transient error in replace_dead and tears down children on abnormal exit" do
    errors = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:info) { |_msg| nil }
    fake_logger.define_singleton_method(:warn) { |_msg| nil }
    fake_logger.define_singleton_method(:error) { |msg| errors << msg }

    supervisor = backend(dispatchers: []).supervisor(mode: :async, only: [:worker])
    supervisor.instance_variable_set(:@logger, fake_logger)
    children = supervisor.instance_variable_get(:@children)
    calls = 0
    allow(children).to receive(:replace_dead).and_wrap_original do |orig, **kwargs|
      calls += 1
      raise Sequel::DatabaseDisconnectError, "transient db blip" if calls == 1

      supervisor.stop
      orig.call(**kwargs)
    end
    allow(supervisor.instance_variable_get(:@sleeper)).to receive(:sleep)

    supervisor.run
    expect(calls).to eq(2)
    expect(errors.any? { |msg| msg.include?("transient db blip") }).to be(true)
    expect(children).to be_empty

    # Abnormal exit during startup still tears down already-started children via ensure.
    aborted = backend(dispatchers: []).supervisor(mode: :async, only: [:worker])
    aborted_children = aborted.instance_variable_get(:@children)
    allow(aborted_children).to receive(:start).and_raise(RuntimeError, "boom during start")
    allow(aborted_children).to receive_messages(empty?: false, stop: nil)
    expect { aborted.send(:work) }.to raise_error(RuntimeError, "boom during start")
    expect(aborted_children).to have_received(:stop)

    failing_stop = backend(dispatchers: []).supervisor(mode: :async, only: [:worker])
    failing_children = failing_stop.instance_variable_get(:@children)
    allow(failing_children).to receive(:stop).and_raise(Sequel::DatabaseDisconnectError, "db lost")
    allow(failing_children).to receive_messages(empty?: false, terminate: nil)
    expect { failing_stop.send(:terminate_gracefully) }.to raise_error(Sequel::DatabaseDisconnectError, "db lost")
    expect(failing_children).to have_received(:terminate)
  end

  it "retains previously loaded dynamic recurring tasks in Scheduler across transient DB errors" do
    task = Mankai::Jobs::Recurring.build("dyn_echo" => {schedule: "every 10 seconds", job: "jobs.echo", args: {n: 9}}).first
    stack.store.recurring_tasks.add(task)
    scheduler = Mankai::Jobs::SQL::Processes::Scheduler.new(
      store: stack.store, tasks: [], builder: stack.builder,
      clock: -> { Time.utc(2027, 1, 2, 12, 0, 0) }, dynamic: true, logger: null_logger
    )

    first_load = scheduler.send(:current_tasks)
    expect(first_load.keys).to eq(["dyn_echo"])

    allow(stack.store.recurring_tasks).to receive(:definitions)
      .and_raise(Sequel::DatabaseDisconnectError, "transient outage")
    retained = scheduler.send(:current_tasks)
    expect(retained.keys).to eq(["dyn_echo"])
  end

  it "stops safely via self-pipe from trap context and closes its pipes on shutdown" do
    worker = Mankai::Jobs::SQL::Processes::Worker.new(
      store: stack.store, logger: null_logger, queues: ["*"], threads: 1,
      polling_interval: 5, runner: stack.runner
    )
    previous = trap("USR1") { worker.stop }
    begin
      worker.send(:boot)
      expect(worker.stopped?).to be(false)
      Process.kill("USR1", Process.pid)
      eventually(timeout: 2) { worker.stopped? }
    ensure
      trap("USR1", previous || "DEFAULT")
      worker.send(:shutdown)
    end

    expect(worker.instance_variable_get(:@stop_reader)).to be_closed
    expect(worker.instance_variable_get(:@stop_writer)).to be_closed
    sleeper = worker.instance_variable_get(:@sleeper)
    expect(sleeper.instance_variable_get(:@reader)).to be_closed
    expect(sleeper.instance_variable_get(:@writer)).to be_closed
  end

  it "handles QUIT via Supervisor self-pipe and closes the signal pipe on exit" do
    supervisor = backend(dispatchers: []).supervisor(mode: :async, only: [:worker])
    thread = Thread.new { supervisor.run_with_signals }

    reader = nil
    writer = nil
    begin
      eventually(timeout: 5) do
        reader = supervisor.instance_variable_get(:@signal_reader)
        writer = supervisor.instance_variable_get(:@signal_writer)
        reader && writer
      end
      supervisor.send(:enqueue_signal, "Q")
      expect(thread.join(10)).not_to be_nil
    ensure
      supervisor.stop
      thread.join(5)
    end

    expect(supervisor.instance_variable_get(:@immediate)).to be(true)
    expect(reader).to be_closed
    expect(writer).to be_closed
    expect(supervisor.instance_variable_get(:@signal_reader)).to be_nil
    expect(supervisor.instance_variable_get(:@signal_writer)).to be_nil
  end
end
