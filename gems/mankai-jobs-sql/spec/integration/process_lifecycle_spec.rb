# frozen_string_literal: true

# Signal handling with forked processes: TERM, INT, QUIT, shutdown timeouts, a killed
# supervisor, and jobs that call exit.
RSpec.describe "forked process lifecycle", if: Process.respond_to?(:fork) do
  let(:job_class) do
    Class.new(Mankai::Jobs::Job) do
      def call(name:, pause: 0, exit_code: nil)
        sleep(pause)
        exit(exit_code) if exit_code
        Success()
      end
    end
  end

  let(:stack) { build_stack({"jobs.work" => job_class.new}, clock: -> { Time.now.utc }) }
  let(:tracked_pids) { [] }

  def start_supervisor(shutdown_timeout: 1)
    backend = Mankai::Jobs::SQL::Backend.new(
      store: stack.store, runner: stack.runner, builder: stack.builder, logger: null_logger,
      options: Mankai::Jobs::SQL::Options.call(
        heartbeat_interval: 1, shutdown_timeout: shutdown_timeout,
        workers: [{queues: ["*"], threads: 3, polling_interval: 0.05}], dispatchers: [{polling_interval: 0.05}]
      )
    )
    DB.disconnect # never share connections across fork
    pid = fork do
      backend.run(mode: :fork)
      exit!(0)
    end
    tracked_pids << pid
    eventually { count(:processes) == 3 }
    pid
  end

  after do
    tracked_pids.each do |pid|
      Process.kill("KILL", pid) if alive?(pid)
      Process.wait(pid)
    rescue Errno::ECHILD
      nil
    end
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  def enqueue(name, **args)
    stack.enqueuer.call("jobs.work", {name: name, **args}).value!
  end

  def status_of(envelope)
    record = DB[tables[:records]].where(uuid: envelope.id).first
    return :finished if record[:finished_at]

    %i[ready scheduled claimed failed].find { DB[tables[_1]].where(job_id: record[:id]).any? }
  end

  def wait_until_running(envelope)
    eventually { status_of(envelope) == :claimed }
  end

  def wait_for_exit(pid, timeout: 15)
    eventually(timeout: timeout) { Process.wait(pid, Process::WNOHANG) }.tap { tracked_pids.delete(pid) }
  end

  it "finishes in-flight jobs on TERM, then deregisters everything" do
    pid = start_supervisor(shutdown_timeout: 5)
    job = enqueue("pause", pause: 1)
    wait_until_running(job)

    Process.kill("TERM", pid)
    wait_for_exit(pid)

    expect(status_of(job)).to eq(:finished)
    expect(count(:processes)).to eq(0)
    expect(count(:claimed)).to eq(0)
  end

  it "treats INT like TERM and survives repeated signals" do
    pid = start_supervisor(shutdown_timeout: 5)
    job = enqueue("pause", pause: 1)
    wait_until_running(job)

    3.times { Process.kill("INT", pid) }
    Process.kill("TERM", pid)
    wait_for_exit(pid)

    expect(status_of(job)).to eq(:finished)
    expect(count(:processes)).to eq(0)
  end

  it "puts jobs that outlive the shutdown timeout back in ready" do
    pid = start_supervisor(shutdown_timeout: 1)
    quick = enqueue("quick")
    stuck = enqueue("stuck", pause: 30)
    wait_until_running(stuck)

    Process.kill("TERM", pid)
    wait_for_exit(pid)

    expect(status_of(quick)).to eq(:finished)
    expect(status_of(stuck)).to eq(:ready)
    expect(count(:processes)).to eq(0)
  end

  it "puts in-flight jobs back in ready on QUIT" do
    pid = start_supervisor
    stuck = enqueue("stuck", pause: 30)
    wait_until_running(stuck)

    Process.kill("QUIT", pid)
    wait_for_exit(pid, timeout: 5)

    expect(status_of(stuck)).to eq(:ready)
    expect(count(:processes)).to eq(0)
  end

  it "lets children finish and exit when the supervisor is killed" do
    pid = start_supervisor
    job = enqueue("pause", pause: 1)
    wait_until_running(job)
    children = DB[tables[:processes]].exclude(kind: "supervisor").select_map(:pid)

    Process.kill("KILL", pid)
    wait_for_exit(pid)

    eventually(timeout: 15) { children.none? { alive?(_1) } }
    expect(status_of(job)).to eq(:finished)
    expect(DB[tables[:processes]].select_map(:kind)).to eq(["supervisor"]) # pruned later by another supervisor
    expect(count(:claimed)).to eq(0)
  end

  it "records a job that calls exit as failed, and keeps the worker running" do
    start_supervisor
    worker_pid = DB[tables[:processes]].where(kind: "worker").get(:pid)
    exiting = enqueue("exit", exit_code: 1)
    eventually { status_of(exiting) == :failed }

    after = enqueue("after")
    eventually { status_of(after) == :finished }
    expect(DB[tables[:processes]].where(kind: "worker").get(:pid)).to eq(worker_pid)
  end

  it "replaces a worker that is stopped on its own, without failing jobs" do
    start_supervisor(shutdown_timeout: 5)
    job = enqueue("pause", pause: 1)
    wait_until_running(job)
    worker_pid = DB[tables[:processes]].where(kind: "worker").get(:pid)

    Process.kill("TERM", worker_pid)

    eventually(timeout: 15) { DB[tables[:processes]].where(kind: "worker").exclude(pid: worker_pid).any? }
    expect(status_of(job)).to eq(:finished)
    expect(count(:failed)).to eq(0)
  end
end
