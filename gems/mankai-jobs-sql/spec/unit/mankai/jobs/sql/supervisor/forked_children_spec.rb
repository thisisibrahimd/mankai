# frozen_string_literal: true

require "logger"
require "stringio"

RSpec.describe Mankai::Jobs::SQL::Supervisor::ForkedChildren do
  let(:fork_lock) { Mutex.new }
  let(:database) { instance_double(Sequel::Database) }
  let(:spec) { Mankai::Jobs::SQL::Supervisor::Spec.new(kind: :worker, options: {}) }
  let(:children) do
    described_class.new(
      build: ->(*, **) {}, store: instance_double(Mankai::Jobs::SQL::Store), logger: Logger.new(StringIO.new),
      on_error: ->(_error) {}, boot_timeout: 5, databases: [database], fork_lock: fork_lock
    )
  end

  # A connection in use by another thread at fork time leaves the child a copy of its lock, held
  # forever. The supervisor's threads take the fork lock while they use the database.
  it "disconnects and forks while holding the fork lock" do
    held = []
    allow(database).to receive(:disconnect) { held << [:disconnect, fork_lock.owned?] }
    allow(children).to receive(:fork) do
      held << [:fork, fork_lock.owned?]
      4242
    end

    children.start(spec, supervisor_id: "s1")
    expect(held).to eq([[:disconnect, true], [:fork, true]])
  end

  it "waits to fork until another thread releases the fork lock" do
    allow(database).to receive(:disconnect)
    allow(children).to receive(:fork).and_return(4242)
    entered = Queue.new
    release = Queue.new
    holder = Thread.new do
      fork_lock.synchronize do
        entered << true
        release.pop
      end
    end
    entered.pop

    starting = Thread.new { children.start(spec, supervisor_id: "s1") }
    Thread.pass until starting.status == "sleep"
    expect(children).not_to have_received(:fork)

    release << true
    [holder, starting].each(&:join)
    expect(children).to have_received(:fork).once
  end

  it "reaps only known child PIDs and removes reaped PIDs from @booting", if: Process.respond_to?(:fork) do
    processes = instance_double(Mankai::Jobs::SQL::ProcessRegistry, find: nil)
    store = instance_double(Mankai::Jobs::SQL::Store, processes: processes)
    managed = described_class.new(
      build: ->(*, **) {}, store: store, logger: Logger.new(StringIO.new),
      on_error: ->(_error) {}, boot_timeout: 5, databases: [database], fork_lock: fork_lock
    )
    allow(database).to receive(:disconnect)
    allow(managed).to receive(:fork).and_return(4242)
    managed.start(spec, supervisor_id: "s1")

    # Start a real unrelated exited child so waitpid2(-1, WNOHANG) would steal it if used.
    DB.disconnect
    done_r, done_w = IO.pipe
    other_pid = Process.fork do
      done_r.close
      done_w.close
      exit!(0)
    end
    done_w.close
    done_r.read
    done_r.close

    status = instance_double(Process::Status, inspect: "#<Process::Status: pid 4242 exit 1>")
    allow(Process).to receive(:waitpid2).and_call_original
    allow(Process).to receive(:waitpid2).with(4242, Process::WNOHANG).and_return([4242, status])

    exited = managed.send(:reap, "s1", warn: false)
    expect(Process).not_to have_received(:waitpid2).with(-1, anything)
    expect(exited).to eq([spec])
    expect(managed).to be_empty
    expect(managed.instance_variable_get(:@booting)).to be_empty

    # Unrelated child was NOT reaped by ForkedChildren.
    expected_other_pid = other_pid
    reaped_pid, other_status = Process.waitpid2(other_pid)
    other_pid = nil
    expect(reaped_pid).to eq(expected_other_pid)
    expect(other_status).to be_success
  ensure
    if other_pid
      begin
        Process.waitpid(other_pid)
      rescue Errno::ECHILD
        nil
      end
    end
  end

  it "purges stale PIDs when Process.waitpid2 raises Errno::ECHILD" do
    database = instance_double(Sequel::Database)
    processes = instance_double(Mankai::Jobs::SQL::ProcessRegistry, find: nil)
    store = instance_double(Mankai::Jobs::SQL::Store, processes: processes)
    managed = described_class.new(
      build: ->(*, **) {}, store: store, logger: Logger.new(StringIO.new),
      on_error: ->(_error) {}, boot_timeout: 5, databases: [database], fork_lock: fork_lock
    )
    allow(database).to receive(:disconnect)
    allow(managed).to receive(:fork).and_return(4242)
    managed.start(spec, supervisor_id: "s1")

    allow(Process).to receive(:waitpid2).with(4242, Process::WNOHANG).and_raise(Errno::ECHILD)

    exited = managed.send(:reap, "s1", warn: false)
    expect(exited).to eq([spec])
    expect(managed).to be_empty
    expect(managed.instance_variable_get(:@booting)).to be_empty
  end

  it "replaces dead children and reports the error when fail_jobs_of hits a transient DB error" do
    database = instance_double(Sequel::Database)
    processes = instance_double(Mankai::Jobs::SQL::ProcessRegistry)
    allow(processes).to receive(:find).and_raise(Sequel::DatabaseDisconnectError, "db down")
    store = instance_double(Mankai::Jobs::SQL::Store, processes: processes)
    errors = []
    managed = described_class.new(
      build: ->(*, **) {}, store: store, logger: Logger.new(StringIO.new),
      on_error: ->(error) { errors << error }, boot_timeout: 5, databases: [database], fork_lock: fork_lock
    )
    allow(database).to receive(:disconnect)
    allow(managed).to receive(:fork).and_return(4242, 4243)
    managed.start(spec, supervisor_id: "s1")

    status = instance_double(Process::Status, inspect: "#<Process::Status: pid 4242 exit 1>")
    allow(Process).to receive(:waitpid2).with(4242, Process::WNOHANG).and_return([4242, status])

    managed.replace_dead(supervisor_id: "s1")

    expect(errors).to all(be_a(Sequel::DatabaseDisconnectError))
    expect(errors.size).to eq(2)
    expect(managed.instance_variable_get(:@children)).to eq(4243 => spec)
  end

  it "escalates from SIGQUIT to SIGKILL in #terminate when a child ignores SIGQUIT", if: Process.respond_to?(:fork) do
    ready_r, ready_w = IO.pipe
    managed = described_class.new(
      build: lambda { |*, **|
        ready_r.close
        trap("QUIT", "IGNORE")
        ready_w.write("ready")
        ready_w.close
        Queue.new.pop
      },
      store: instance_double(Mankai::Jobs::SQL::Store), logger: Logger.new(StringIO.new),
      on_error: ->(_error) {}, boot_timeout: 5, databases: [DB],
      fork_lock: fork_lock, terminate_timeout: 0.1
    )

    managed.start(spec, supervisor_id: "s1")
    ready_w.close
    expect(ready_r.read(5)).to eq("ready")
    ready_r.close

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    managed.terminate
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    expect(managed).to be_empty
    expect(managed.instance_variable_get(:@booting)).to be_empty
    expect(elapsed).to be < 2.0
  end

  it "resets inherited parent SIGQUIT trap before @build.call so boot-time SIGQUIT exits promptly",
    if: Process.respond_to?(:fork) do
    ready_r, ready_w = IO.pipe
    previous_quit = trap("QUIT") {}
    managed = described_class.new(
      build: lambda { |*, **|
        ready_r.close
        ready_w.write("booting")
        ready_w.close
        Queue.new.pop
      },
      store: instance_double(Mankai::Jobs::SQL::Store), logger: Logger.new(StringIO.new),
      on_error: ->(_error) {}, boot_timeout: 5, databases: [DB],
      fork_lock: fork_lock, terminate_timeout: 2.0
    )

    managed.start(spec, supervisor_id: "s1")
    ready_w.close
    expect(ready_r.read(7)).to eq("booting")
    ready_r.close

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    managed.terminate
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    expect(managed).to be_empty
    expect(elapsed).to be < 1.0
  ensure
    trap("QUIT", previous_quit || "DEFAULT")
  end
end
